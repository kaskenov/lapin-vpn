import Foundation

// A connection without a terminal (background mode) gets one-time codes through a socket:
// it listens on `~/.config/lapin/.<profile>.otp` while openconnect waits for a code, and
// `lapin otp <profile>` connects and sends it. The code only passes through memory.
//
// Protocol: the sender writes `code <code>`; the connection answers `ok` and stops listening.

public func otpSocketURL(named name: String) -> URL {
    configDirectory.appendingPathComponent(".\(name).otp")
}

/// Listens for one code from `lapin otp`. Only the current user's processes are accepted.
public final class CodeWaiter {
    private let path: String
    private let listener: Int32

    public init(socketPath: String) throws {
        path = socketPath
        listener = try listenOnSocket(at: socketPath)
    }

    deinit {
        close(listener)
        unlink(path)
    }

    /// Waits for a code until `stopped` returns true; nil then.
    public func wait(until stopped: () -> Bool) -> String? {
        while !stopped() {
            guard let connection = acceptConnection(on: listener, timeout: 0.5) else { continue }
            defer { close(connection) }
            guard peerUserID(of: connection) == getuid() else { continue }
            guard let message = LineReader(socket: connection).next()?.line, message.hasPrefix("code ") else { continue }
            let code = String(message.dropFirst("code ".count))
            guard !code.isEmpty else { continue }
            try? sendLine("ok", to: connection)
            return code
        }
        return nil
    }
}

/// Hands a one-time code to the connection waiting on `socketPath`.
public func sendOneTimeCode(_ code: String, socketPath: String) throws {
    let connection: Int32
    do {
        connection = try connectToSocket(at: socketPath)
    } catch {
        throw LapinError("The connection isn't waiting for a one-time code.")
    }
    defer { close(connection) }
    try sendLine("code \(code)", to: connection)
    guard LineReader(socket: connection).next()?.line == "ok" else {
        throw LapinError("The connection didn't take the code.")
    }
}
