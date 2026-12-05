import Foundation
import LapinCore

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

/// Reacts to the connection's life cycle: notifications and hooks. Called from the reconnect loop
/// and, for `tunnelUp`, from the interface-detection timer.
final class SessionEvents {
    private let name: String
    private let profile: Profile
    private let lock = NSLock()
    private var recovering = false
    private var hasBeenUp = false
    private var sessionInterface: String?
    /// Hooks run one at a time, so onDisconnect waits for a still-running onConnect.
    private let hooks = DispatchQueue(label: "lapin.hooks")

    init(name: String, profile: Profile) {
        self.name = name
        self.profile = profile
    }

    func tunnelUp(interface: String) {
        let (wasRecovering, isFirst) = lock.withLock { () -> (Bool, Bool) in
            defer {
                recovering = false
                hasBeenUp = true
                sessionInterface = interface
            }
            return (recovering, !hasBeenUp)
        }
        if wasRecovering { notify("Reconnected.") }
        if let command = profile.onConnect {
            let event: HookEvent = isFirst ? .connect : .reconnect
            hooks.async { self.run("onConnect", command, interface: interface, event: event) }
        }
    }

    /// Call after openconnect exits, before lapin exits or waits to reconnect.
    func sessionEnded() {
        let interface = lock.withLock { () -> String? in
            defer { sessionInterface = nil }
            return sessionInterface
        }
        // Only undo what onConnect did: a session whose tunnel never came up gets no onDisconnect.
        guard let interface, let command = profile.onDisconnect else { return }
        hooks.sync { run("onDisconnect", command, interface: interface, event: .disconnect) }
    }

    func connectionLost() {
        lock.withLock { recovering = true }
        notify("Connection lost. Reconnecting…")
    }

    func gaveUp(after attempts: Int) {
        notify("Gave up reconnecting after \(attempts) failed tries.")
    }

    private func notify(_ message: String) {
        guard profile.resolvedNotifications else { return }
        postNotification(title: "lapin: \(name)", message: message)
    }

    private func run(_ key: String, _ command: String, interface: String, event: HookEvent) {
        let environment = hookEnvironment(profile: name, interface: interface, event: event)
        switch runHook(command, environment: environment) {
        case .succeeded:
            break
        case .failed(let status):
            fputs("lapin: warning: \(key) exited with status \(status).\n", stderr)
        case .timedOut:
            fputs("lapin: warning: \(key) didn't finish within 30 seconds and was stopped.\n", stderr)
        case .couldNotStart(let reason):
            fputs("lapin: warning: \(key) could not start: \(reason)\n", stderr)
        }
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
    for message in conflicts(with: profile, named: name) {
        fputs("lapin: warning: \(message)\n", stderr)
    }

    if let keepAlive = profile.resolvedKeepAlive {
        fputs("lapin: pinging \(keepAlive.host) every \(keepAlive.intervalMinutes) min to keep the session from going idle.\n", stderr)
    }

    let recorder = SessionRecorder(name: name, profile: profile)
    defer { recorder.remove() }
    let events = SessionEvents(name: name, profile: profile)
    recorder.onTunnelUp = { events.tunnelUp(interface: $0) }

    // Get the password as the current user before escalating to root.
    if let command = profile.passwordCommand {
        // Run again before every login, so a rotated password is picked up on reconnect.
        let first = try runPasswordCommand(command)
        var isFirst = true
        let result = try runConnection(profile, hipReport: hipReport, recorder: recorder, events: events) {
            if isFirst {
                isFirst = false
                return first
            }
            return try runPasswordCommand(command)
        }
        return result.exitCode
    }

    // Without a saved password, ask for one and keep it in memory for this run's reconnects.
    let savedPassword = try readPassword(for: profile)
    let password: String
    if let savedPassword {
        password = savedPassword
    } else {
        guard isatty(STDIN_FILENO) == 1 else {
            throw LapinError("No saved password for '\(name)'. Run 'lapin password \(name)' first.")
        }
        password = try promptSecret("VPN password for \(profile.username)@\(profile.host) (not saved): ")
        guard !password.isEmpty else { throw LapinError("Empty password, not connecting.") }
    }

    let result = try runConnection(profile, hipReport: hipReport, recorder: recorder, events: events) { password }
    if savedPassword == nil, result.hasConnected, keychainItem(for: profile) != nil {
        offerToSave(password, for: profile, named: name)
    }
    return result.exitCode
}

/// Once a typed password has worked, asks whether to keep it in the keychain.
private func offerToSave(_ password: String, for profile: Profile, named name: String) {
    // The connection is over, so Ctrl+C may end lapin again instead of being swallowed.
    signal(SIGINT, SIG_DFL)
    print("Save the VPN password for '\(name)' in the keychain? [y/N] ", terminator: "")
    fflush(stdout)
    guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else { return }
    do {
        try storePassword(password, for: profile)
        print("Password for '\(name)' saved in the keychain.")
    } catch {
        fputs("lapin: \(error)\n", stderr)
    }
}

/// Runs openconnect until the user stops it or reconnecting gives up. `hasConnected` is true
/// once any session lasted long enough to count as working. `password` is called before each login.
private func runConnection(
    _ profile: Profile,
    hipReport: String?,
    recorder: SessionRecorder,
    events: SessionEvents,
    password: () throws -> String
) throws -> (exitCode: Int32, hasConnected: Bool) {

    let arguments = openconnectArguments(for: profile, hipReport: hipReport, user: NSUserName())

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

    // `lapin status` reads the tunnel interface from the state file; watch for it to come up.
    let interfaceWatch = DispatchSource.makeTimerSource(queue: .global())
    interfaceWatch.schedule(deadline: .now() + 2, repeating: 2)
    interfaceWatch.setEventHandler { recorder.detectInterfaceIfNeeded() }
    interfaceWatch.resume()

    var hasConnected = false
    var failedAttempts = 0
    while true {
        let startedAt = Date()
        recorder.sessionStarting()
        let status: Int32
        do {
            let pid = try startOpenconnect(arguments, password: password())
            state.setPid(pid)
            status = waitForExit(pid)
            state.setPid(0)
        } catch where hasConnected {
            // Reconnecting: a failing passwordCommand counts as a failed attempt, not the end.
            fputs("lapin: \(error)\n", stderr)
            status = 1
        }

        events.sessionEnded()

        // A session that ended within a minute most likely never worked (wrong password, bad host),
        // so the first attempt isn't retried and repeated quick failures eventually give up.
        let lasted = Date().timeIntervalSince(startedAt) >= 60
        if lasted {
            hasConnected = true
            failedAttempts = 0
        } else {
            failedAttempts += 1
        }

        guard profile.resolvedReconnect, !state.isStopped else { return (status, hasConnected) }

        guard hasConnected, failedAttempts < 10 else {
            if hasConnected {
                fputs("lapin: giving up after \(failedAttempts) failed reconnects.\n", stderr)
                events.gaveUp(after: failedAttempts)
            }
            return (status, hasConnected)
        }

        let delay = min(5 << min(failedAttempts, 4), 60)
        fputs("lapin: connection lost (openconnect exited with \(status)); reconnecting in \(delay)s. Ctrl+C to stop.\n", stderr)
        // One notification per drop, not one per failed retry.
        if lasted { events.connectionLost() }
        guard state.waitBeforeReconnect(seconds: delay) else { return (status, hasConnected) }
    }
}
