import Foundation

/// Quotes a value for `/bin/sh`, which openconnect uses to run the `-s` script.
public func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Starts a program in lapin's own process group with the terminal's stdout/stderr.
///
/// Foundation's `Process` puts each child in a new process group. In a terminal that group is in
/// the background, so the kernel stops nano and sudo (SIGTTOU/SIGTTIN) as soon as they use the
/// terminal, and Ctrl+C never reaches them. posix_spawn without POSIX_SPAWN_SETPGROUP avoids that.
/// `quiet` sends stdout/stderr to /dev/null instead, for background helpers. `standardInput`,
/// `standardOutput`, and `standardError` replace single streams with the given descriptors, and
/// `environment` adds variables to lapin's own. `newProcessGroup` puts the child in a group of its
/// own (with the child's pid as its id), so it can be killed along with its children and Ctrl+C
/// doesn't reach it. `newSession` detaches it from the terminal entirely (a new session without a
/// controlling terminal), so closing the terminal doesn't end it. `descriptors` passes more open
/// descriptors, mapping the child's descriptor number to one of lapin's.
public func spawn(
    _ path: String,
    _ arguments: [String],
    standardInput: Int32? = nil,
    standardOutput: Int32? = nil,
    standardError: Int32? = nil,
    quiet: Bool = false,
    environment: [String: String] = [:],
    newProcessGroup: Bool = false,
    newSession: Bool = false,
    descriptors: [Int32: Int32] = [:]
) throws -> pid_t {
    var fileActions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    if let standardInput {
        posix_spawn_file_actions_adddup2(&fileActions, standardInput, STDIN_FILENO)
    } else {
        posix_spawn_file_actions_addinherit_np(&fileActions, STDIN_FILENO)
    }
    for (descriptor, replacement) in [(STDOUT_FILENO, standardOutput), (STDERR_FILENO, standardError)] {
        if let replacement {
            posix_spawn_file_actions_adddup2(&fileActions, replacement, descriptor)
        } else if quiet {
            posix_spawn_file_actions_addopen(&fileActions, descriptor, "/dev/null", O_WRONLY, 0)
        } else {
            posix_spawn_file_actions_addinherit_np(&fileActions, descriptor)
        }
    }

    // A source may be another mapping's target (a socket at 4 going to 3 while a pipe goes to 4),
    // so each source is first copied above every target.
    let firstFree = (descriptors.keys.max() ?? STDERR_FILENO) + 1
    var copies: [Int32] = []
    defer { copies.forEach { close($0) } }
    for (target, source) in descriptors.sorted(by: { $0.key < $1.key }) {
        let copy = fcntl(source, F_DUPFD_CLOEXEC, firstFree)
        guard copy >= 0 else {
            throw LapinError("Could not pass descriptor \(source) to \(path): \(String(cString: strerror(errno)))")
        }
        copies.append(copy)
        posix_spawn_file_actions_adddup2(&fileActions, copy, target)
    }

    // Close every other descriptor in the child, and give it default handling of the signals lapin catches or ignores.
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Children start with no blocked signals: a child spawned from a dispatch queue or test thread
    // would otherwise inherit its mask, and never see SIGTERM.
    var flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
    var noSignals = sigset_t()
    sigemptyset(&noSignals)
    posix_spawnattr_setsigmask(&attributes, &noSignals)
    if newProcessGroup {
        flags |= POSIX_SPAWN_SETPGROUP
        posix_spawnattr_setpgroup(&attributes, 0)
    }
    if newSession {
        flags |= POSIX_SPAWN_SETSID
    }
    posix_spawnattr_setflags(&attributes, Int16(flags))
    var defaultSignals = sigset_t()
    sigemptyset(&defaultSignals)
    sigaddset(&defaultSignals, SIGINT)
    sigaddset(&defaultSignals, SIGTERM)
    // Background lapin ignores these; its children shouldn't inherit that.
    sigaddset(&defaultSignals, SIGHUP)
    sigaddset(&defaultSignals, SIGPIPE)
    posix_spawnattr_setsigdefault(&attributes, &defaultSignals)

    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var variables = ProcessInfo.processInfo.environment
    variables.merge(environment) { _, new in new }
    let envp = variables.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { envp.forEach { free($0) } }

    var pid: pid_t = 0
    let result = posix_spawn(&pid, path, &fileActions, &attributes, argv, envp)
    guard result == 0 else {
        throw LapinError("Could not start \(path): \(String(cString: strerror(result)))")
    }
    return pid
}

/// Runs a non-interactive program and returns its stdout, or nil if it couldn't start or failed.
/// stdin and stderr go to /dev/null, so it never touches the terminal.
public func runCapturing(_ path: String, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return nil
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
}

/// Waits for the child and returns its exit code, or 128 + signal number if it was killed.
public func waitForExit(_ pid: pid_t) -> Int32 {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
        guard errno == EINTR else { return 1 }
    }
    let signal = status & 0x7f
    return signal == 0 ? (status >> 8) & 0xff : 128 + signal
}