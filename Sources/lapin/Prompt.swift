import Foundation
import LapinCore

/// Prompts on the terminal without echoing input.
func promptSecret(_ prompt: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: 1024)
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
        throw LapinError("Could not read password from terminal.")
    }
    defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return String(cString: buffer)
}
