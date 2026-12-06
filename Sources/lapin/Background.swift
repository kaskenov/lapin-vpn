import Foundation
import LapinCore

// `lapin up -d` runs three processes besides openconnect:
//
// - the foreground lapin reads the password, runs sudo (which may ask for the Mac password), and
//   shows the output until the tunnel is up, then exits;
// - the detached lapin (`__daemon`, the user's own, in a new session without a terminal) runs the
//   connection, reconnects, hooks, and notifications, writing its output to the log;
// - the root helper (`__helper`, started by sudo, detaching itself as `__helper-run`) starts and
//   stops openconnect when the detached lapin asks. See Supervisor.swift.
//
// The foreground and detached lapin talk over a socket pair (descriptor 3 in the detached one):
//   foreground -> detached: `password <password>`, then `sudo-done <sudo's exit status>`
//   detached -> foreground: `sudo <socket path> <token>`; `otp <question>` when it waits for a
//   one-time code (the foreground asks and sends it like `lapin otp`); `up <interface>` or `exit <code>`
// The detached lapin's output also goes to the foreground through a pipe (descriptor 4) until `up`.

/// The real path of the running lapin binary, for starting the detached lapin and the root helper.
func lapinExecutablePath() -> String {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
    guard let resolved = realpath(buffer, nil) else { return String(cString: buffer) }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// `lapin up <profile> -d`.
func startInBackground(_ profile: Profile, named name: String, json: Bool) throws -> Int32 {
    try checkExecutables(profile)
    guard !isConnected(named: name) else {
        throw LapinError("'\(name)' is already connected. Disconnect it with 'lapin down \(name)'.")
    }
    let (password, typed) = try initialPassword(for: profile, named: name)

    var pair: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
        throw LapinError("Could not create socket pair: \(String(cString: strerror(errno)))")
    }
    for end in pair { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
    let output = try makePipe()
    let null = open("/dev/null", O_RDONLY)
    let daemon: pid_t
    do {
        daemon = try spawn(
            lapinExecutablePath(), ["__daemon", name], standardInput: null, quiet: true,
            newSession: true, descriptors: [3: pair[1], 4: output.write]
        )
    } catch {
        [null, pair[0], pair[1], output.read, output.write].forEach { close($0) }
        throw error
    }
    [null, pair[1], output.write].forEach { close($0) }
    let control = pair[0]
    try sendLine("password \(password)", to: control)

    let copied = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(output.read, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            _ = buffer.withUnsafeBytes { write(STDERR_FILENO, $0.baseAddress, count) }
        }
        close(output.read)
        copied.signal()
    }

    // Ctrl+C before the tunnel is up stops the detached lapin too.
    signal(SIGINT) { _ in }
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    interrupt.setEventHandler { kill(daemon, SIGTERM) }
    interrupt.resume()
    defer { interrupt.cancel() }

    var sudoFailed = false
    let reader = LineReader(socket: control)
    while let (line, _) = reader.next() {
        if line.hasPrefix("sudo ") {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 3 else { break }
            let status = runHelperWithSudo(socketPath: parts[1], token: parts[2], profile: profile, named: name)
            sudoFailed = status != 0
            try? sendLine("sudo-done \(status)", to: control)
        } else if line.hasPrefix("otp ") {
            // The detached lapin waits for the code on its socket; ask here on its behalf.
            guard isInteractive, let code = try? promptSecret(String(line.dropFirst("otp ".count))), !code.isEmpty else { continue }
            do {
                try sendOneTimeCode(code, socketPath: otpSocketURL(named: name).path)
            } catch {
                fputs("lapin: \(error)\n", stderr)
            }
        } else if line.hasPrefix("up ") {
            _ = copied.wait(timeout: .now() + 2)
            let interface = String(line.dropFirst("up ".count))
            if json {
                print(try prettyJSON(currentStatus(of: [name])))
            } else {
                print("'\(name)' is connected in the background (\(interface)). 'lapin logs \(name) -f' shows its output; 'lapin down \(name)' disconnects.")
            }
            if typed, keychainItem(for: profile) != nil {
                offerToSave(password, for: profile, named: name)
            }
            return ExitCode.ok
        } else if line.hasPrefix("exit ") {
            _ = copied.wait(timeout: .now() + 2)
            let code = Int32(line.dropFirst("exit ".count)) ?? ExitCode.failure
            if sudoFailed, !isInteractive {
                throw LapinError("sudo needs your Mac password; run 'lapin up \(name) -d' in a terminal, or 'sudo -v' first.", kind: .needsInput("sudo"))
            }
            return code
        }
    }
    _ = copied.wait(timeout: .now() + 2)
    throw LapinError("The background connection stopped before the tunnel came up; see 'lapin logs \(name)'.")
}

/// Runs `sudo lapin __helper …` in the foreground, so sudo can ask for the Mac password here.
private func runHelperWithSudo(socketPath: String, token: String, profile: Profile, named name: String) -> Int32 {
    let arguments = openconnectArguments(
        for: profile, named: name, hipReport: profile.resolvedHipReport, user: NSUserName(), lapinPath: lapinExecutablePath()
    )
    // Without a terminal sudo can't ask; -n makes it fail at once instead.
    let sudoArguments = (isInteractive ? [] : ["-n"]) + [lapinExecutablePath(), "__helper", socketPath, "--"] + arguments
    do {
        let (tokenRead, tokenWrite) = try makePipe()
        let pid = try spawn("/usr/bin/sudo", sudoArguments, standardInput: tokenRead)
        close(tokenRead)
        let line = Array((token + "\n").utf8)
        _ = line.withUnsafeBytes { write(tokenWrite, $0.baseAddress, $0.count) }
        close(tokenWrite)
        return waitForExit(pid)
    } catch {
        fputs("lapin: \(error)\n", stderr)
        return ExitCode.failure
    }
}

/// `lapin __daemon <profile>`: the detached lapin.
func runDaemon(named name: String) -> Int32 {
    let control: Int32 = 3
    signal(SIGHUP, SIG_IGN)
    signal(SIGPIPE, SIG_IGN)
    guard let sink = try? LogSink(url: logURL(named: name), attachedTo: 4) else { return ExitCode.failure }
    dup2(sink.input, STDOUT_FILENO)
    dup2(sink.input, STDERR_FILENO)
    close(sink.input)
    setvbuf(stdout, nil, _IOLBF, 0)
    fputs("lapin \(LapinVersion.current): connecting '\(name)' in the background (pid \(getpid())).\n", stderr)

    let lock = NSLock()
    var attached = true
    func tell(_ line: String) {
        lock.withLock { if attached { try? sendLine(line, to: control) } }
    }
    func detach() {
        lock.withLock {
            guard attached else { return }
            attached = false
            close(control)
        }
        sink.detach()
    }

    var exitCode = ExitCode.failure
    do {
        let reader = LineReader(socket: control)
        guard let first = reader.next(), first.line.hasPrefix("password ") else {
            throw LapinError("'lapin up' didn't pass the password.")
        }
        let password = String(first.line.dropFirst("password ".count))
        let profile = try loadProfile(named: name)
        exitCode = try withConnectionSession(profile, named: name, background: true, onTunnelUp: { interface in
            tell("up \(interface)")
            detach()
        }) { recorder, events in
            let link = try HelperLink(socketPath: helperSocketURL(named: name).path)
            tell("sudo \(link.socketPath) \(link.token)")
            guard let reply = reader.next(), reply.line == "sudo-done 0" else {
                throw LapinError("sudo didn't start the root helper.")
            }
            try link.waitForHelper(timeout: 30)
            let codeInput = CodeInput.socket(named: name, events: events) { question in tell("otp \(question)") }
            return try runConnection(
                profile, named: name, launcher: .helper(link), codeInput: codeInput, recorder: recorder, events: events,
                password: passwordSource(for: profile, first: password)
            ).exitCode
        }
    } catch {
        fputs("lapin: \(error)\n", stderr)
        exitCode = (error as? LapinError)?.exitCode ?? ExitCode.failure
    }
    fputs("lapin: '\(name)' disconnected (exit code \(exitCode)).\n", stderr)
    tell("exit \(exitCode)")
    fflush(stdout)
    close(STDOUT_FILENO)
    close(STDERR_FILENO)
    sink.waitUntilDone(timeout: 2)
    return exitCode
}

/// `sudo lapin __helper <socket> -- <openconnect command line>`, with the token on stdin. Starts the
/// helper in a new session, so it outlives sudo and the terminal, and returns once it's connected.
func runHelperLauncher(_ arguments: [String]) -> Int32 {
    guard geteuid() == 0 else {
        fputs("lapin: __helper is started by 'lapin up -d' through sudo.\n", stderr)
        return ExitCode.usage
    }
    guard arguments.count >= 3, arguments[1] == "--", let token = readLine() else { return ExitCode.usage }
    do {
        let (tokenRead, tokenWrite) = try makePipe()
        let (readyRead, readyWrite) = try makePipe()
        _ = try spawn(
            lapinExecutablePath(), ["__helper-run"] + arguments,
            standardInput: tokenRead, standardOutput: readyWrite, standardError: readyWrite, newSession: true
        )
        close(tokenRead)
        close(readyWrite)
        let line = Array((token + "\n").utf8)
        _ = line.withUnsafeBytes { write(tokenWrite, $0.baseAddress, $0.count) }
        close(tokenWrite)
        let reply = String(decoding: FileHandle(fileDescriptor: readyRead, closeOnDealloc: true).readDataToEndOfFile(), as: UTF8.self)
        guard reply == "ready\n" else {
            fputs(reply.isEmpty ? "lapin: the root helper didn't start.\n" : reply, stderr)
            return ExitCode.failure
        }
        return ExitCode.ok
    } catch {
        fputs("lapin: \(error)\n", stderr)
        return ExitCode.failure
    }
}

/// `lapin __helper-run <socket> -- <openconnect command line>`: the root helper itself.
func runHelperProcess(_ arguments: [String]) -> Int32 {
    signal(SIGHUP, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    signal(SIGPIPE, SIG_IGN)
    guard geteuid() == 0, arguments.count >= 3, arguments[1] == "--", let token = readLine() else {
        return ExitCode.usage
    }
    let command = Array(arguments.dropFirst(2))
    do {
        let socket = try connectToSocket(at: arguments[0])
        // Only talk to the lapin of the user who ran sudo.
        guard let user = ProcessInfo.processInfo.environment["SUDO_UID"].flatMap(uid_t.init),
              peerUserID(of: socket) == user else {
            throw LapinError("The socket \(arguments[0]) doesn't belong to the user who ran sudo.")
        }
        try sendLine("hello \(token)", to: socket)
        print("ready")
        fflush(stdout)
        let null = open("/dev/null", O_RDWR)
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] { dup2(null, descriptor) }
        close(null)
        runHelper(socket: socket, arguments: command)
        return ExitCode.ok
    } catch {
        print("lapin: \(error)")
        return ExitCode.failure
    }
}

private func requireProfile(named name: String) throws {
    guard FileManager.default.fileExists(atPath: try profileURL(named: name).path) else {
        throw LapinError("Profile '\(name)' not found.")
    }
}

/// `lapin down [profile]` and `lapin down --all`: SIGTERM to each profile's lapin, which disconnects
/// as on Ctrl+C, then waits until they're gone.
func disconnect(named name: String?, all: Bool) throws -> Int32 {
    let names = all ? profileNames().filter(isConnected(named:)) : [name ?? "default"]
    if all, names.isEmpty {
        print("No profiles are connected.")
        return ExitCode.ok
    }
    for name in names {
        try requireProfile(named: name)
        guard isConnected(named: name) else {
            throw LapinError("'\(name)' is not connected.", kind: .notConnected)
        }
        guard let state = readSessionState(named: name), state.pid > 0 else {
            throw LapinError("'\(name)' was connected by an older lapin; press Ctrl+C in its terminal.")
        }
        kill(state.pid, SIGTERM)
        if !all { print("Disconnecting '\(name)'…") }
    }
    if all { print("Disconnecting \(names.map { "'\($0)'" }.joined(separator: ", "))…") }

    var waiting = Set(names)
    // openconnect logs out of the gateway first, which can take a while on a bad network.
    let deadline = Date().addingTimeInterval(90)
    while !waiting.isEmpty, Date() < deadline {
        usleep(200_000)
        for name in waiting.sorted() where !isConnected(named: name) {
            print("Disconnected '\(name)'.")
            waiting.remove(name)
        }
    }
    guard waiting.isEmpty else {
        let list = waiting.sorted().map { "'\($0)'" }.joined(separator: ", ")
        throw LapinError("\(list) still disconnecting after 90 seconds; see 'lapin logs'.")
    }
    return ExitCode.ok
}

/// `lapin otp [profile] [--stdin]`: hands a one-time code to a connection that waits for one.
func sendCode(named name: String, fromStandardInput: Bool) throws -> Int32 {
    try requireProfile(named: name)
    guard isConnected(named: name) else {
        throw LapinError("'\(name)' is not connected.", kind: .notConnected)
    }
    let socketPath = otpSocketURL(named: name).path
    guard FileManager.default.fileExists(atPath: socketPath) else {
        throw LapinError("'\(name)' isn't waiting for a one-time code.")
    }
    let code: String
    if fromStandardInput {
        code = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespaces)
    } else {
        try requireInteractive(for: "otp", "No terminal to ask for the code; use 'lapin otp \(name) --stdin'.")
        code = try promptSecret("One-time code for \(name): ")
    }
    guard !code.isEmpty else { throw LapinError("No code given.", kind: .usage) }
    try sendOneTimeCode(code, socketPath: socketPath)
    return ExitCode.ok
}

/// `lapin logs [profile] [-f]`.
func showLogs(named name: String, follow: Bool) throws -> Int32 {
    try requireProfile(named: name)
    let url = logURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("No log for '\(name)' yet; background connections ('lapin up \(name) -d') write one.")
    }
    if follow {
        return waitForExit(try spawn("/usr/bin/tail", ["-n", "50", "-F", url.path]))
    }
    FileHandle.standardOutput.write(try Data(contentsOf: url))
    return ExitCode.ok
}
