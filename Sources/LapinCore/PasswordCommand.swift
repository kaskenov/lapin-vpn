import Foundation

/// Runs the profile's `passwordCommand` with `/bin/sh -c` as the current user and returns the first
/// line of its stdout. stdin and stderr stay on the terminal, so the command can ask to be unlocked
/// and show its own errors.
public func runPasswordCommand(_ command: String) throws -> String {
    var pipeEnds: [Int32] = [0, 0]
    guard pipe(&pipeEnds) == 0 else {
        throw LapinError("Could not create pipe: \(String(cString: strerror(errno)))")
    }
    let (readEnd, writeEnd) = (pipeEnds[0], pipeEnds[1])
    let pid: pid_t
    do {
        pid = try spawn("/bin/sh", ["-c", command], standardOutput: writeEnd)
    } catch {
        close(readEnd)
        close(writeEnd)
        throw error
    }
    close(writeEnd)
    let output = FileHandle(fileDescriptor: readEnd, closeOnDealloc: true).readDataToEndOfFile()
    let status = waitForExit(pid)
    guard status == 0 else {
        throw LapinError("passwordCommand failed with exit status \(status).")
    }
    guard let password = firstLine(of: output), !password.isEmpty else {
        throw LapinError("passwordCommand printed no password.")
    }
    return password
}

/// The first line of the output without its line ending (`\n` or `\r\n`), or nil if it isn't UTF-8.
public func firstLine(of output: Data) -> String? {
    guard let text = String(data: output, encoding: .utf8) else { return nil }
    var line = text.unicodeScalars.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map {
        String(String.UnicodeScalarView($0))
    } ?? ""
    if line.hasSuffix("\r") { line.removeLast() }
    return line
}
