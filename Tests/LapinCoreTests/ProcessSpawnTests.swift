import Foundation
import Testing
import LapinCore

struct ShellQuoteTests {
    @Test func wrapsPlainPath() {
        #expect(shellQuote("/opt/homebrew/bin/vpn-slice") == "'/opt/homebrew/bin/vpn-slice'")
    }

    @Test func escapesEmbeddedSingleQuote() {
        #expect(shellQuote("it's") == "'it'\\''s'")
    }
}
private func readAll(_ descriptor: Int32) -> String {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 256)
    while true {
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else { break }
        data.append(contentsOf: buffer[0..<count])
    }
    close(descriptor)
    return String(decoding: data, as: UTF8.self)
}

@Test func passedDescriptorsDontOverwriteEachOther() throws {
    // The second pipe's write end sits at the descriptor the first one is mapped to. Tests run in
    // parallel and get the lowest free descriptors, so these are far above what they use.
    let target = (500..<600).first { fcntl($0, F_GETFD) == -1 && fcntl($0 + 1, F_GETFD) == -1 }!
    let first = try makePipe(), second = try makePipe()
    guard dup2(second.write, target) == target else { throw LapinError("dup2 failed") }
    close(second.write)
    let pid = try spawn(
        "/bin/bash", ["-c", "echo first >&\(target); echo second >&\(target + 1)"],
        descriptors: [target: first.write, target + 1: target]
    )
    close(first.write)
    close(target)
    #expect(readAll(first.read) == "first\n")
    #expect(readAll(second.read) == "second\n")
    #expect(waitForExit(pid) == 0)
}
