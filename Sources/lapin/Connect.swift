import Foundation
import LapinCore

/// State shared between the reconnect loop, the signal handlers, and the tunnel check.
final class ConnectionState {
    private let lock = NSLock()
    private var stopped = false
    private var currentPid: pid_t = 0
    private var terminateSession: ((Int32) -> Void)?
    private var restartRequested = false
    private var codeEntered = false
    private let wakeUp = DispatchSemaphore(value: 0)

    var isStopped: Bool { lock.withLock { stopped } }

    var pid: pid_t { lock.withLock { currentPid } }

    /// The running openconnect, and how to send it a signal (directly, or through the root helper).
    func setSession(pid: pid_t, terminate: @escaping (Int32) -> Void) {
        lock.withLock {
            currentPid = pid
            terminateSession = terminate
        }
    }

    func endSession() {
        lock.withLock {
            currentPid = 0
            terminateSession = nil
        }
    }

    /// Ends the openconnect session `pid` so the loop logs in again right away. Does nothing if the
    /// user stopped the connection or that session is already over.
    func restart(pid: pid_t) -> Bool {
        lock.withLock {
            guard !stopped, pid > 0, currentPid == pid else { return false }
            restartRequested = true
            terminateSession?(SIGTERM)
            return true
        }
    }

    /// Whether the session that just ended was stopped by `restart(pid:)`; resets the flag.
    func takeRestartRequest() -> Bool {
        lock.withLock {
            defer { restartRequested = false }
            return restartRequested
        }
    }

    func noteCodeEntered() { lock.withLock { codeEntered = true } }

    /// Whether a one-time code was sent in the session that just ended; resets the flag.
    func takeCodeEntered() -> Bool {
        lock.withLock {
            defer { codeEntered = false }
            return codeEntered
        }
    }

    /// Marks the connection as finished by the user and interrupts a pending reconnect delay.
    func stop(forwarding signal: Int32? = nil) {
        let terminate = lock.withLock { () -> ((Int32) -> Void)? in
            stopped = true
            return terminateSession
        }
        if let signal { terminate?(signal) }
        wakeUp.signal()
    }

    /// Sleeps for the delay; returns false if the user stopped the connection meanwhile.
    func waitBeforeReconnect(seconds: Int) -> Bool {
        _ = wakeUp.wait(timeout: .now() + .seconds(seconds))
        return !isStopped
    }
}

/// After wake or a network change, gives openconnect a grace period to resume the session by itself,
/// pinging a host behind the tunnel; if it doesn't answer, restarts the session.
final class TunnelCheck {
    private let host: String
    private let state: ConnectionState
    private let queue = DispatchQueue(label: "lapin.tunnel-check")
    private let lock = NSLock()
    private var checking = false
    static let gracePeriod: TimeInterval = 15

    init(host: String, state: ConnectionState) {
        self.host = host
        self.state = state
    }

    func trigger(_ event: SystemEvent) {
        let pid = state.pid
        guard pid > 0 else { return }
        let alreadyChecking = lock.withLock { () -> Bool in
            defer { checking = true }
            return checking
        }
        guard !alreadyChecking else { return }
        queue.async {
            defer { self.lock.withLock { self.checking = false } }
            self.check(pid: pid, after: event)
        }
    }

    private func check(pid: pid_t, after event: SystemEvent) {
        let reason = event == .wake ? "woke from sleep" : "network changed"
        fputs("lapin: \(reason); checking that \(host) still answers through the tunnel.\n", stderr)
        let deadline = Date().addingTimeInterval(Self.gracePeriod)
        repeat {
            sleep(3)
            guard !state.isStopped, state.pid == pid else { return }
            if pingSucceeds(host) { return }
        } while Date() < deadline
        if state.restart(pid: pid) {
            fputs("lapin: the tunnel didn't recover within \(Int(Self.gracePeriod))s; logging in again.\n", stderr)
        }
    }
}

/// Reacts to the connection's life cycle: notifications, hooks, and the events file read by
/// `lapin status --watch`. Called from the reconnect loop and, for `tunnelUp`, from the
/// interface-detection timer.
final class SessionEvents {
    private let name: String
    private let profile: Profile
    private let log: EventLog
    private let lock = NSLock()
    private var recovering = false
    private var hasBeenUp = false
    private var sessionInterface: String?
    private var reconnects = 0
    /// Hooks run one at a time, so onDisconnect waits for a still-running onConnect.
    private let hooks = DispatchQueue(label: "lapin.hooks")

    init(name: String, profile: Profile) {
        self.name = name
        self.profile = profile
        log = EventLog(name: name)
    }

    private func record(_ kind: ConnectionEvent.Kind, interface: String? = nil, input: String? = nil, exitCode: Int32? = nil) {
        let count = lock.withLock { reconnects }
        log.append(ConnectionEvent(kind, profile: name, interface: interface, reconnects: count, input: input, exitCode: exitCode))
    }

    /// Call before each login.
    func sessionStarting() {
        let isFirst = lock.withLock { () -> Bool in
            defer { if hasBeenUp || recovering { reconnects += 1 } }
            return !hasBeenUp && !recovering
        }
        record(isFirst ? .connecting : .reconnecting)
    }

    /// Call once lapin is about to exit.
    func finished(exitCode: Int32) {
        record(.disconnected, exitCode: exitCode)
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
        record(.connected, interface: interface)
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

    func connectionLost(waitsForEnter: Bool = false) {
        lock.withLock { recovering = true }
        record(.lost)
        notify(waitsForEnter ? "Connection lost. Press Enter in the terminal to log in again." : "Connection lost. Reconnecting…")
    }

    /// openconnect waits for a one-time code that has to come from `lapin otp`.
    func needsCode() {
        record(.needsInput, input: "otp")
        notify("One-time code needed: run 'lapin otp \(name)'.")
    }

    func gaveUp(after attempts: Int) {
        record(.gaveUp)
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

/// Where one-time codes come from, for profiles with `"mfa": "prompt"`.
struct CodeInput {
    /// Returns the code for openconnect's prompt, or nil to give up the login.
    let ask: (_ openconnectPrompt: String, _ state: ConnectionState) -> String?
    /// Called before logging in again (each login needs a new code); false stops the connection.
    let beforeRetry: (_ reason: String, _ state: ConnectionState, _ events: SessionEvents, _ lost: Bool) -> Bool

    /// Asks on the terminal, and waits for Enter before logging in again.
    static func terminal(named name: String) -> CodeInput {
        CodeInput(
            ask: { prompt, state in
                while !state.isStopped {
                    guard let code = try? promptSecret(oneTimeCodePrompt(for: name, openconnectPrompt: prompt)) else { return nil }
                    guard !state.isStopped else { return nil }
                    if !code.isEmpty { return code }
                }
                return nil
            },
            beforeRetry: { reason, state, events, lost in
                fputs("lapin: \(reason) Press Enter to log in again with a new one-time code, Ctrl+C to stop.\n", stderr)
                if lost { events.connectionLost(waitsForEnter: true) }
                return waitForEnter(state)
            }
        )
    }

    /// Waits for `lapin otp <profile>`, with a needs_input event and a notification. `onWaiting` is
    /// called with the question for a terminal that can ask on the user's behalf.
    static func socket(named name: String, events: SessionEvents, onWaiting: @escaping (String) -> Void) -> CodeInput {
        CodeInput(
            ask: { prompt, state in
                guard !state.isStopped else { return nil }
                let waiter: CodeWaiter
                do {
                    waiter = try CodeWaiter(socketPath: otpSocketURL(named: name).path)
                } catch {
                    fputs("lapin: \(error)\n", stderr)
                    return nil
                }
                fputs("lapin: waiting for the one-time code; send it with 'lapin otp \(name)'.\n", stderr)
                events.needsCode()
                onWaiting(oneTimeCodePrompt(for: name, openconnectPrompt: prompt))
                return waiter.wait(until: { state.isStopped })
            },
            beforeRetry: { reason, state, events, lost in
                fputs("lapin: \(reason) Logging in again; it will need a new one-time code ('lapin otp \(name)').\n", stderr)
                if lost { events.connectionLost() }
                return !state.isStopped
            }
        )
    }
}

/// How openconnect is started: with sudo from a terminal, or through the root helper in background mode.
enum Launcher {
    case sudo
    case helper(HelperLink)

    /// Starts openconnect and returns it with a way to send it a signal.
    func start(_ arguments: [String], password: String, answerPrompt: ((String) -> String?)?) throws -> (OpenconnectProcess, terminate: (Int32) -> Void) {
        switch self {
        case .sudo:
            let process = try startOpenconnect(arguments, password: password, answerPrompt: answerPrompt)
            return (process, { kill(process.pid, $0) })
        case .helper(let link):
            let process = try startOpenconnect(password: password, answerPrompt: answerPrompt) { standardInput, standardError in
                let pid = try link.start(standardInput: standardInput, output: standardError ?? STDERR_FILENO)
                return (pid, link.waitForExit)
            }
            // The helper sends SIGTERM whatever the signal: openconnect logs out and tears down either way.
            return (process, { _ in link.stop() })
        }
    }
}

func checkExecutables(_ profile: Profile) throws {
    for path in [profile.resolvedOpenconnectPath, profile.resolvedVpnSlicePath] + [profile.resolvedHipReport].compactMap({ $0 }) {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw LapinError("Not executable: \(path)")
        }
    }
}

/// The password for the first login: from passwordCommand, the keychain, or typed (`typed` is
/// true then, so lapin can offer to save it once it worked).
func initialPassword(for profile: Profile, named name: String) throws -> (password: String, typed: Bool) {
    if let command = profile.passwordCommand {
        return (try runPasswordCommand(command), false)
    }
    if let saved = try readPassword(for: profile) {
        return (saved, false)
    }
    try requireInteractive(for: "password", "No saved password for '\(name)'. Run 'lapin password \(name)' first.")
    let password = try promptSecret("VPN password for \(profile.username)@\(profile.gateway) (not saved): ")
    guard !password.isEmpty else { throw LapinError("Empty password, not connecting.") }
    return (password, true)
}

/// The password for each login: the first one as given; later ones from passwordCommand again (so a
/// rotated password is picked up on reconnect), or the same one.
func passwordSource(for profile: Profile, first: String) -> () throws -> String {
    var isFirst = true
    return {
        defer { isFirst = false }
        guard !isFirst, let command = profile.passwordCommand else { return first }
        return try runPasswordCommand(command)
    }
}

/// Takes the profile's lock, warns about conflicts, and keeps the state and events files for the
/// duration of `body`, which returns lapin's exit code. `onTunnelUp` is called with the interface
/// each time a session's tunnel comes up.
func withConnectionSession(
    _ profile: Profile,
    named name: String,
    background: Bool = false,
    onTunnelUp: ((String) -> Void)? = nil,
    _ body: (SessionRecorder, SessionEvents) throws -> Int32
) throws -> Int32 {
    // Held until lapin exits; the descriptor is intentionally never closed.
    _ = try acquireConnectionLock(named: name)
    for message in conflicts(with: profile, named: name) {
        fputs("lapin: warning: \(message)\n", stderr)
    }

    if let keepAlive = profile.resolvedKeepAlive {
        fputs("lapin: pinging \(keepAlive.host) every \(keepAlive.intervalMinutes) min to keep the session from going idle.\n", stderr)
    }

    let recorder = SessionRecorder(name: name, profile: profile, background: background)
    defer { recorder.remove() }
    let events = SessionEvents(name: name, profile: profile)
    recorder.onTunnelUp = { interface in
        events.tunnelUp(interface: interface)
        onTunnelUp?(interface)
    }
    var exitCode = ExitCode.failure
    defer { events.finished(exitCode: exitCode) }
    exitCode = try body(recorder, events)
    return exitCode
}

func connect(_ profile: Profile, named name: String) throws -> Int32 {
    try checkExecutables(profile)
    if profile.promptsForCode {
        try requireInteractive(for: "otp", "'\(name)' has mfa: \"prompt\", which needs a terminal to ask for the one-time code.")
    }
    return try withConnectionSession(profile, named: name) { recorder, events in
        // Get the password as the current user before escalating to root.
        let (password, typed) = try initialPassword(for: profile, named: name)
        let result = try runConnection(
            profile, named: name, launcher: .sudo, codeInput: .terminal(named: name), recorder: recorder, events: events,
            password: passwordSource(for: profile, first: password)
        )
        if typed, result.hasConnected, keychainItem(for: profile) != nil {
            offerToSave(password, for: profile, named: name)
        }
        return result.exitCode
    }
}

/// Once a typed password has worked, asks whether to keep it in the keychain.
func offerToSave(_ password: String, for profile: Profile, named name: String) {
    guard isInteractive else { return }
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
func runConnection(
    _ profile: Profile,
    named name: String,
    launcher: Launcher,
    codeInput: CodeInput,
    recorder: SessionRecorder,
    events: SessionEvents,
    password: () throws -> String
) throws -> (exitCode: Int32, hasConnected: Bool) {

    let arguments = openconnectArguments(
        for: profile, named: name, hipReport: profile.resolvedHipReport, user: NSUserName(), lapinPath: lapinExecutablePath()
    )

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
    // A SIGTERM sent only to lapin (not the whole group, e.g. by `lapin down`) is forwarded; sudo
    // or the root helper passes it on to openconnect.
    let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    termSource.setEventHandler { state.stop(forwarding: SIGTERM) }
    termSource.resume()

    // Keep sudo's timestamp fresh so a reconnect hours later doesn't wait for the Mac password.
    // The root helper of background mode doesn't need sudo again.
    // A dispatch source released without ever being resumed crashes the process, so each timer
    // exists only if it runs.
    var sudoKeepAliveTimer: DispatchSourceTimer?
    if profile.resolvedReconnect, case .sudo = launcher {
        let sudoKeepAlive = DispatchSource.makeTimerSource(queue: .global())
        sudoKeepAlive.schedule(deadline: .now() + 60, repeating: 60)
        sudoKeepAlive.setEventHandler {
            if let pid = try? spawn("/usr/bin/sudo", ["-n", "-v"], quiet: true) { _ = waitForExit(pid) }
        }
        sudoKeepAlive.resume()
        sudoKeepAliveTimer = sudoKeepAlive
    }

    // openconnect's dead peer detection doesn't count as activity for the gateway's idle timeout;
    // a ping through the tunnel does. Failed pings (tunnel still coming up) are harmless.
    var tunnelKeepAliveTimer: DispatchSourceTimer?
    if let keepAlive = profile.resolvedKeepAlive {
        let tunnelKeepAlive = DispatchSource.makeTimerSource(queue: .global())
        let interval = keepAlive.intervalMinutes * 60
        tunnelKeepAlive.schedule(deadline: .now() + .seconds(interval), repeating: .seconds(interval))
        tunnelKeepAlive.setEventHandler {
            if let pid = try? spawn("/sbin/ping", ["-c", "1", "-t", "5", "-q", keepAlive.host], quiet: true) {
                _ = waitForExit(pid)
            }
        }
        tunnelKeepAlive.resume()
        tunnelKeepAliveTimer = tunnelKeepAlive
    }
    defer {
        sudoKeepAliveTimer?.cancel()
        tunnelKeepAliveTimer?.cancel()
    }

    // After sleep or a Wi-Fi change openconnect may keep retrying a dead session for a long time.
    // With mfa, a new login needs a code, so openconnect gets its own chance to resume the session.
    var systemEvents: SystemEventMonitor?
    if profile.resolvedReconnect, profile.resolvedReconnectOnNetworkChange, !profile.promptsForCode {
        if let host = profile.tunnelCheckHost {
            let check = TunnelCheck(host: host, state: state)
            systemEvents = SystemEventMonitor(queue: DispatchQueue(label: "lapin.system-events")) { check.trigger($0) }
            systemEvents?.start()
        }
    }
    defer { withExtendedLifetime(systemEvents) {} }

    // `lapin status` reads the tunnel interface from the state file; watch for it to come up.
    let interfaceWatch = DispatchSource.makeTimerSource(queue: .global())
    interfaceWatch.schedule(deadline: .now() + 2, repeating: 2)
    interfaceWatch.setEventHandler { recorder.detectInterfaceIfNeeded() }
    interfaceWatch.resume()

    // openconnect asks for the one-time code after the password; the code is never stored.
    let answerPrompt: ((String) -> String?)? = !profile.promptsForCode ? nil : { prompt in
        guard let code = codeInput.ask(prompt, state) else { return nil }
        state.noteCodeEntered()
        return code
    }

    var hasConnected = false
    var failedAttempts = 0
    while true {
        let startedAt = Date()
        recorder.sessionStarting()
        events.sessionStarting()
        let status: Int32
        do {
            let (process, terminate) = try launcher.start(arguments, password: password(), answerPrompt: answerPrompt)
            state.setSession(pid: process.pid, terminate: terminate)
            status = process.waitForExit()
            state.endSession()
        } catch let error as HelperGone {
            fputs("lapin: \(error); run 'lapin up \(name) -d' again to reconnect.\n", stderr)
            events.sessionEnded()
            events.gaveUp(after: failedAttempts)
            return (ExitCode.failure, hasConnected)
        } catch where hasConnected {
            // Reconnecting: a failing passwordCommand counts as a failed attempt, not the end.
            fputs("lapin: \(error)\n", stderr)
            status = 1
        }

        events.sessionEnded()
        let restarted = state.takeRestartRequest()
        let codeEntered = state.takeCodeEntered()

        // A session that ended within a minute most likely never worked (wrong password, bad host),
        // so the first attempt isn't retried and repeated quick failures eventually give up.
        // A session lapin restarted after a network change did work.
        let lasted = restarted || Date().timeIntervalSince(startedAt) >= 60
        if lasted {
            hasConnected = true
            failedAttempts = 0
        } else {
            failedAttempts += 1
        }

        guard profile.resolvedReconnect, !state.isStopped else { return (status, hasConnected) }

        if profile.promptsForCode {
            // Every login needs a new code, so wait for the user instead of retrying on a timer.
            // A quick failure after a code (mistyped or expired) may be tried again too.
            guard hasConnected || codeEntered, failedAttempts < 10 else {
                if failedAttempts >= 10 {
                    fputs("lapin: giving up after \(failedAttempts) failed logins.\n", stderr)
                    events.gaveUp(after: failedAttempts)
                }
                return (status, hasConnected)
            }
            let reason = lasted ? "connection lost (openconnect exited with \(status))." : "login failed; was the code mistyped or expired?"
            guard codeInput.beforeRetry(reason, state, events, lasted) else { return (status, hasConnected) }
            continue
        }

        if restarted {
            events.connectionLost()
            continue
        }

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
