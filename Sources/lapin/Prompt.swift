import Foundation
import LapinCore

/// Whether lapin may ask questions: stdin is a terminal and `--non-interactive` wasn't given.
var isInteractive = isatty(STDIN_FILENO) == 1

/// Throws the "needs input" error (exit code 3) unless lapin may ask.
func requireInteractive(for input: String, _ message: @autoclosure () -> String) throws {
    guard isInteractive else { throw LapinError(message(), kind: .needsInput(input)) }
}

/// Prompts on the terminal without echoing input.
func promptSecret(_ prompt: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: 1024)
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
        throw LapinError("Could not read password from terminal.")
    }
    defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return String(cString: buffer)
}

/// Waits for the user to press Enter; false on Ctrl+C (`state` stopped), end of input, or no terminal.
func waitForEnter(_ state: ConnectionState) -> Bool {
    guard isInteractive else { return false }
    // Ignore keys pressed before the question.
    tcflush(STDIN_FILENO, TCIFLUSH)
    while !state.isStopped {
        var poller = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        if poll(&poller, 1, 500) > 0 {
            return readLine() != nil && !state.isStopped
        }
    }
    return false
}
