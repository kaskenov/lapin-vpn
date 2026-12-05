import Foundation
import Testing
import LapinCore

private func socketPath() -> String {
    FileManager.default.temporaryDirectory.appendingPathComponent("lo-\(UUID().uuidString.prefix(8)).otp").path
}

@Test func codeReachesTheWaiter() throws {
    let path = socketPath()
    let waiter = try CodeWaiter(socketPath: path)
    let sent = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        try? sendOneTimeCode("123456", socketPath: path)
        sent.signal()
    }
    #expect(waiter.wait(until: { false }) == "123456")
    #expect(sent.wait(timeout: .now() + 5) == .success)
}

@Test func socketIsOwnerOnly() throws {
    let path = socketPath()
    let waiter = try CodeWaiter(socketPath: path)
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    #expect(mode.map { $0 & 0o077 } == 0)
    withExtendedLifetime(waiter) {}
}

@Test func waiterRemovesItsSocket() throws {
    let path = socketPath()
    do {
        let waiter = try CodeWaiter(socketPath: path)
        withExtendedLifetime(waiter) {}
    }
    #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func malformedMessagesAreIgnored() throws {
    let path = socketPath()
    let waiter = try CodeWaiter(socketPath: path)
    Thread.detachNewThread {
        if let socket = try? connectToSocket(at: path) {
            try? sendLine("hello", to: socket)
            close(socket)
        }
        try? sendOneTimeCode("42", socketPath: path)
    }
    #expect(waiter.wait(until: { false }) == "42")
}

@Test func stoppingEndsTheWait() throws {
    let waiter = try CodeWaiter(socketPath: socketPath())
    let start = Date()
    var checks = 0
    #expect(waiter.wait(until: { checks += 1; return checks > 2 }) == nil)
    #expect(Date().timeIntervalSince(start) < 5)
}

@Test func sendingWithoutAWaiterFails() {
    #expect(throws: LapinError.self) { try sendOneTimeCode("1", socketPath: socketPath()) }
}
