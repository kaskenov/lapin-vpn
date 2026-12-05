import Foundation

/// A connected profile holds an exclusive flock on this file. The kernel releases it when
/// lapin exits for any reason, so a crash never leaves a profile stuck as "connected".
public func lockURL(named name: String) -> URL {
    configDirectory.appendingPathComponent(".\(name).lock")
}

/// Returns the locked file descriptor; keep it open for as long as the connection runs.
public func acquireConnectionLock(named name: String) throws -> Int32 {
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

public func isConnected(named name: String) -> Bool {
    let descriptor = open(lockURL(named: name).path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    // Closing the descriptor drops the shared lock again if we got it.
    defer { close(descriptor) }
    return flock(descriptor, LOCK_SH | LOCK_NB) != 0
}

/// Routes, hosts or logins the profile shares with profiles that are already connected.
public func conflicts(with profile: Profile, named name: String) -> [String] {
    var messages: [String] = []
    for otherName in profileNames() where otherName != name && isConnected(named: otherName) {
        guard let other = try? loadProfile(named: otherName) else { continue }

        if other.host.caseInsensitiveCompare(profile.host) == .orderedSame && other.username == profile.username {
            messages.append("'\(otherName)' is connected to the same gateway as the same user; the gateway may disconnect it.")
        }
        for route in profile.routes {
            guard let network = Network(route) else { continue }
            for otherRoute in other.routes where Network(otherRoute).map(network.overlaps) == true {
                messages.append("route \(route) overlaps \(otherRoute) from connected profile '\(otherName)'; traffic in the overlap goes through whichever tunnel connected last.")
            }
        }
        let sharedHosts = Set(profile.hosts.map { $0.lowercased() }).intersection(other.hosts.map { $0.lowercased() })
        for host in sharedHosts.sorted() {
            messages.append("host \(host) is also in connected profile '\(otherName)'; /etc/hosts will use whichever entry comes first.")
        }
    }
    return messages
}

/// The `openconnect` command line (without `sudo`) for the profile. The CLI and any future
/// privileged helper must both build it here so they can't drift apart.
public func openconnectArguments(for profile: Profile, hipReport: String?, user: String) -> [String] {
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
        arguments += ["--csd-wrapper=\(hipReport)", "--csd-user=\(user)"]
    }
    if let certificate = profile.resolvedCertificate {
        arguments.append("--certificate=\(certificate)")
    }
    if let key = profile.resolvedCertificateKey {
        arguments.append("--sslkey=\(key)")
    }
    arguments += profile.openconnectArguments ?? []
    arguments.append(profile.host)
    return arguments
}

/// Starts `sudo openconnect …` and hands it the VPN password on stdin.
public func startOpenconnect(_ arguments: [String], password: String) throws -> pid_t {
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
