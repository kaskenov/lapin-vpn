import Foundation

/// An IPv4 or IPv6 subnet parsed from CIDR notation; a bare address is treated as a single host.
struct Network {
    let bytes: [UInt8]
    let prefixLength: Int

    init?(_ string: String) {
        let parts = string.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let address = String(parts[0])
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if inet_pton(AF_INET, address, &ipv4) == 1 {
            bytes = withUnsafeBytes(of: &ipv4) { Array($0) }
        } else if inet_pton(AF_INET6, address, &ipv6) == 1 {
            bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
        } else {
            return nil
        }
        let maxLength = bytes.count * 8
        if parts.count == 2 {
            guard let length = Int(parts[1]), (0...maxLength).contains(length) else { return nil }
            prefixLength = length
        } else {
            prefixLength = maxLength
        }
    }

    /// Two subnets overlap when they agree on every bit of the shorter prefix.
    func overlaps(_ other: Network) -> Bool {
        guard bytes.count == other.bytes.count else { return false }
        var remaining = min(prefixLength, other.prefixLength)
        for (lhs, rhs) in zip(bytes, other.bytes) where remaining > 0 {
            let mask: UInt8 = remaining >= 8 ? 0xFF : 0xFF << (8 - remaining)
            if lhs & mask != rhs & mask { return false }
            remaining -= 8
        }
        return true
    }
}

/// A connected profile holds an exclusive flock on this file. The kernel releases it when
/// lapin exits for any reason, so a crash never leaves a profile stuck as "connected".
func lockURL(named name: String) -> URL {
    configDirectory.appendingPathComponent(".\(name).lock")
}

/// Returns the locked file descriptor; keep it open for as long as the connection runs.
func acquireConnectionLock(named name: String) throws -> Int32 {
    let descriptor = open(lockURL(named: name).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
        throw LapinError("Could not create lock file: \(String(cString: strerror(errno)))")
    }
    // Retry briefly: another lapin may be probing the lock with isConnected(named:) right now.
    for attempt in 0..<5 {
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
        if attempt < 4 { usleep(100_000) }
    }
    close(descriptor)
    throw LapinError("Profile '\(name)' is already connected in another terminal.")
}

func isConnected(named name: String) -> Bool {
    let descriptor = open(lockURL(named: name).path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    // Closing the descriptor drops the shared lock again if we got it.
    defer { close(descriptor) }
    return flock(descriptor, LOCK_SH | LOCK_NB) != 0
}

/// Warns about routes, hosts or logins shared with profiles that are already connected.
func warnAboutConflicts(with profile: Profile, named name: String) {
    func warn(_ message: String) { fputs("lapin: warning: \(message)\n", stderr) }

    for otherName in profileNames() where otherName != name && isConnected(named: otherName) {
        guard let other = try? loadProfile(named: otherName) else { continue }

        if other.host.caseInsensitiveCompare(profile.host) == .orderedSame && other.username == profile.username {
            warn("'\(otherName)' is connected to the same gateway as the same user; the gateway may disconnect it.")
        }
        for route in profile.routes {
            guard let network = Network(route) else { continue }
            for otherRoute in other.routes where Network(otherRoute).map(network.overlaps) == true {
                warn("route \(route) overlaps \(otherRoute) from connected profile '\(otherName)'; traffic in the overlap goes through whichever tunnel connected last.")
            }
        }
        let sharedHosts = Set(profile.hosts.map { $0.lowercased() }).intersection(other.hosts.map { $0.lowercased() })
        for host in sharedHosts.sorted() {
            warn("host \(host) is also in connected profile '\(otherName)'; /etc/hosts will use whichever entry comes first.")
        }
    }
}

/// State shared between the reconnect loop and the signal handlers.
final class ConnectionState {
    private let lock = NSLock()
    private var stopped = false
    private var currentPid: pid_t = 0
    private let wakeUp = DispatchSemaphore(value: 0)

    var isStopped: Bool { lock.withLock { stopped } }

    func setPid(_ pid: pid_t) { lock.withLock { currentPid = pid } }

    /// Marks the connection as finished by the user and interrupts a pending reconnect delay.
    func stop(forwarding signal: Int32? = nil) {
        let pid = lock.withLock { () -> pid_t in
            stopped = true
            return currentPid
        }
        if let signal, pid > 0 { kill(pid, signal) }
        wakeUp.signal()
    }

    /// Sleeps for the delay; returns false if the user stopped the connection meanwhile.
    func waitBeforeReconnect(seconds: Int) -> Bool {
        _ = wakeUp.wait(timeout: .now() + .seconds(seconds))
        return !isStopped
    }
}

func connect(_ profile: Profile, named name: String) throws -> Int32 {
    let hipReport = profile.resolvedHipReport
    for path in [profile.resolvedOpenconnectPath, profile.resolvedVpnSlicePath] + [hipReport].compactMap({ $0 }) {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw LapinError("Not executable: \(path)")
        }
    }

    // Held until lapin exits; the descriptor is intentionally never closed.
    _ = try acquireConnectionLock(named: name)
    warnAboutConflicts(with: profile, named: name)

    if let keepAlive = profile.resolvedKeepAlive {
        fputs("lapin: pinging \(keepAlive.host) every \(keepAlive.intervalMinutes) min to keep the session from going idle.\n", stderr)
    }

    // Read the keychain as the current user before escalating to root.
    let password = try readPassword(for: profile, named: name)

    let script = ([profile.resolvedVpnSlicePath] + profile.routes + profile.hosts)
        .map(shellQuote)
        .joined(separator: " ")

    var arguments = [
        profile.resolvedOpenconnectPath,
        "--protocol=\(profile.resolvedProtocol)",
        "-u", profile.username,
        "--passwd-on-stdin",
        "-s", script,
    ]
    if let hipReport {
        // openconnect runs as root; the report script doesn't need to.
        arguments += ["--csd-wrapper=\(hipReport)", "--csd-user=\(NSUserName())"]
    }
    arguments += profile.openconnectArguments ?? []
    arguments.append(profile.host)

    // Ctrl+C reaches the whole foreground process group, so sudo/openconnect get it directly.
    // lapin installs no-op handlers (reset to default in the child) so it stays alive
    // until openconnect has finished tearing down routes and DNS.
    signal(SIGINT) { _ in }
    signal(SIGTERM) { _ in }

    // The main thread is blocked in waitpid, so the handlers run on a background queue.
    let state = ConnectionState()
    let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    intSource.setEventHandler { state.stop() }
    intSource.resume()
    // A SIGTERM sent only to lapin (not the whole group) is forwarded; sudo relays it to openconnect.
    let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    termSource.setEventHandler { state.stop(forwarding: SIGTERM) }
    termSource.resume()

    // Keep sudo's timestamp fresh so a reconnect hours later doesn't wait for the Mac password.
    let sudoKeepAlive = DispatchSource.makeTimerSource(queue: .global())
    if profile.resolvedReconnect {
        sudoKeepAlive.schedule(deadline: .now() + 60, repeating: 60)
        sudoKeepAlive.setEventHandler {
            if let pid = try? spawn("/usr/bin/sudo", ["-n", "-v"], quiet: true) { _ = waitForExit(pid) }
        }
        sudoKeepAlive.resume()
    }

    // openconnect's dead peer detection doesn't count as activity for the gateway's idle timeout;
    // a ping through the tunnel does. Failed pings (tunnel still coming up) are harmless.
    let tunnelKeepAlive = DispatchSource.makeTimerSource(queue: .global())
    if let keepAlive = profile.resolvedKeepAlive {
        let interval = keepAlive.intervalMinutes * 60
        tunnelKeepAlive.schedule(deadline: .now() + .seconds(interval), repeating: .seconds(interval))
        tunnelKeepAlive.setEventHandler {
            if let pid = try? spawn("/sbin/ping", ["-c", "1", "-t", "5", "-q", keepAlive.host], quiet: true) {
                _ = waitForExit(pid)
            }
        }
        tunnelKeepAlive.resume()
    }

    var hasConnected = false
    var failedAttempts = 0
    while true {
        let startedAt = Date()
        let pid = try startOpenconnect(arguments, password: password)
        state.setPid(pid)
        let status = waitForExit(pid)
        state.setPid(0)

        guard profile.resolvedReconnect, !state.isStopped else { return status }

        // A session that ended within a minute most likely never worked (wrong password, bad host),
        // so the first attempt isn't retried and repeated quick failures eventually give up.
        let lasted = Date().timeIntervalSince(startedAt) >= 60
        if lasted {
            hasConnected = true
            failedAttempts = 0
        } else {
            failedAttempts += 1
        }
        guard hasConnected, failedAttempts < 10 else {
            if hasConnected { fputs("lapin: giving up after \(failedAttempts) failed reconnects.\n", stderr) }
            return status
        }

        let delay = min(5 << min(failedAttempts, 4), 60)
        fputs("lapin: connection lost (openconnect exited with \(status)); reconnecting in \(delay)s. Ctrl+C to stop.\n", stderr)
        guard state.waitBeforeReconnect(seconds: delay) else { return status }
    }
}

/// Starts `sudo openconnect …` and hands it the VPN password on stdin.
func startOpenconnect(_ arguments: [String], password: String) throws -> pid_t {
    // sudo prompts for the Mac password on /dev/tty, so stdin carries only the VPN password.
    var pipeEnds: [Int32] = [0, 0]
    guard pipe(&pipeEnds) == 0 else {
        throw LapinError("Could not create pipe: \(String(cString: strerror(errno)))")
    }
    let (readEnd, writeEnd) = (pipeEnds[0], pipeEnds[1])

    let pid: pid_t
    do {
        pid = try spawn("/usr/bin/sudo", arguments, standardInput: readEnd)
    } catch {
        close(readEnd)
        close(writeEnd)
        throw error
    }
    close(readEnd)

    let line = Array((password + "\n").utf8)
    _ = line.withUnsafeBytes { write(writeEnd, $0.baseAddress, $0.count) }
    close(writeEnd)
    return pid
}