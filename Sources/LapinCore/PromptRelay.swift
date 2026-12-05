import Foundation

/// Copies `source` to `destination` line by line until EOF. When the output stops in the middle of
/// a line for `idle` seconds, that partial line is a prompt waiting for input (openconnect writes
/// prompts to stderr without a newline and then reads stdin): it isn't copied; `answer` is called
/// with it, and the answer plus a newline is written to `input`. A nil answer closes `input`.
public func relayPrompts(from source: Int32, to destination: Int32, input: Int32, idle: TimeInterval = 0.4, answer: (String) -> String?) {
    var input: Int32? = input
    var partial: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4096)

    func write(_ bytes: [UInt8], to descriptor: Int32) {
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR { continue }
                return
            }
            offset += written
        }
    }

    while true {
        var poller = pollfd(fd: source, events: Int16(POLLIN), revents: 0)
        let timeout: Int32 = partial.isEmpty ? -1 : Int32(idle * 1000)
        let ready = poll(&poller, 1, timeout)
        if ready < 0 {
            if errno == EINTR { continue }
            break
        }
        if ready == 0 {
            let prompt = String(decoding: partial, as: UTF8.self)
            partial = []
            guard let descriptor = input else { continue }
            if let reply = answer(prompt) {
                write(Array((reply + "\n").utf8), to: descriptor)
            } else {
                close(descriptor)
                input = nil
            }
            continue
        }
        let count = read(source, &buffer, buffer.count)
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { break }
        partial += buffer[..<count]
        if let lastNewline = partial.lastIndex(of: UInt8(ascii: "\n")) {
            write(Array(partial[...lastNewline]), to: destination)
            partial.removeSubrange(...lastNewline)
        }
    }
    write(partial, to: destination)
    if let input { close(input) }
}

/// What lapin asks on the terminal for an openconnect prompt, keeping openconnect's own label
/// (e.g. "Challenge") as a hint in case the server asks for something else.
public func oneTimeCodePrompt(for name: String, openconnectPrompt: String) -> String {
    let label = openconnectPrompt
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        .trimmingCharacters(in: .whitespaces)
    return label.isEmpty ? "One-time code for \(name): " : "One-time code for \(name) (\(label)): "
}

/// A running openconnect; with a prompt relay, `waitForExit()` also waits for the relay to finish
/// copying the last output.
public struct OpenconnectProcess {
    public let pid: pid_t
    fileprivate let wait: () -> Int32
    fileprivate let relayFinished: DispatchSemaphore?

    public func waitForExit() -> Int32 {
        let status = wait()
        _ = relayFinished?.wait(timeout: .now() + 2)
        return status
    }
}

/// Starts `sudo openconnect …` and hands it the VPN password on stdin. With `answerPrompt`, stdin
/// stays open and openconnect's stderr goes through `relayPrompts`, so later prompts (a one-time
/// code) are answered after openconnect asks for them, never before.
public func startOpenconnect(_ arguments: [String], password: String, answerPrompt: ((String) -> String?)? = nil) throws -> OpenconnectProcess {
    // sudo prompts for the Mac password on /dev/tty, so stdin carries only the VPN password.
    try startOpenconnect(password: password, answerPrompt: answerPrompt) { standardInput, standardError in
        let pid = try spawn("/usr/bin/sudo", arguments, standardInput: standardInput, standardError: standardError)
        return (pid, { waitForExit(pid) })
    }
}

/// Like `startOpenconnect(_:password:answerPrompt:)`, with `launch` starting openconnect with the
/// given stdin and stderr (nil: lapin's own). `launch` returns its pid and how to wait for its exit
/// status; the descriptors are closed after it returns.
public func startOpenconnect(
    password: String,
    answerPrompt: ((String) -> String?)?,
    launch: (_ standardInput: Int32, _ standardError: Int32?) throws -> (pid: pid_t, wait: () -> Int32)
) throws -> OpenconnectProcess {
    let (stdinRead, stdinWrite) = try makePipe()
    var stderrPipe: (read: Int32, write: Int32)?
    if answerPrompt != nil {
        do {
            stderrPipe = try makePipe()
        } catch {
            close(stdinRead)
            close(stdinWrite)
            throw error
        }
    }

    let launched: (pid: pid_t, wait: () -> Int32)
    do {
        launched = try launch(stdinRead, stderrPipe?.write)
    } catch {
        [stdinRead, stdinWrite, stderrPipe?.read, stderrPipe?.write].compactMap { $0 }.forEach { close($0) }
        throw error
    }
    close(stdinRead)
    if let stderrPipe { close(stderrPipe.write) }

    let line = Array((password + "\n").utf8)
    _ = line.withUnsafeBytes { write(stdinWrite, $0.baseAddress, $0.count) }

    guard let answerPrompt, let stderrPipe else {
        close(stdinWrite)
        return OpenconnectProcess(pid: launched.pid, wait: launched.wait, relayFinished: nil)
    }
    let finished = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        relayPrompts(from: stderrPipe.read, to: STDERR_FILENO, input: stdinWrite, answer: answerPrompt)
        close(stderrPipe.read)
        finished.signal()
    }
    return OpenconnectProcess(pid: launched.pid, wait: launched.wait, relayFinished: finished)
}

/// A pipe whose ends aren't inherited by programs lapin starts later (pings, hooks).
public func makePipe() throws -> (read: Int32, write: Int32) {
    var ends: [Int32] = [0, 0]
    guard pipe(&ends) == 0 else {
        throw LapinError("Could not create pipe: \(String(cString: strerror(errno)))")
    }
    for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
    return (ends[0], ends[1])
}
