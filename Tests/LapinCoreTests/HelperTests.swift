import Foundation
import Testing
import LapinCore

/// Runs `runHelper` against a `HelperLink` in this process, as the current user, with a shell
/// script standing in for openconnect.
private func withHelper(script: String, _ body: (HelperLink) throws -> Void) throws {
    let socketPath = FileManager.default.temporaryDirectory.appendingPathComponent("lh-\(UUID().uuidString.prefix(8)).sock").path
    let link = try HelperLink(socketPath: socketPath, helperUserID: getuid())
    let helperDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        guard let socket = try? connectToSocket(at: socketPath) else {
            helperDone.signal()
            return
        }
        try? sendLine("hello \(link.token)", to: socket)
        runHelper(socket: socket, arguments: ["/bin/sh", "-c", script])
        close(socket)
        helperDone.signal()
    }
    try link.waitForHelper(timeout: 5)
    try body(link)
    link.disconnect()
    #expect(helperDone.wait(timeout: .now() + 10) == .success)
}

/// Starts the script through the link with a password on stdin; returns the pid and the read end
/// of its output.
private func start(_ link: HelperLink, password: String) throws -> (pid: pid_t, output: Int32) {
    let input = try makePipe(), output = try makePipe()
    let pid = try link.start(standardInput: input.read, output: output.write)
    close(input.read)
    close(output.write)
    let line = Array((password + "\n").utf8)
    _ = line.withUnsafeBytes { write(input.write, $0.baseAddress, $0.count) }
    close(input.write)
    return (pid, output.read)
}

private func readAll(_ descriptor: Int32) -> String {
    String(decoding: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true).readDataToEndOfFile(), as: UTF8.self)
}

struct HelperTests {
    @Test func startsWithPassedDescriptorsAndReportsExit() throws {
        try withHelper(script: #"read password; echo "got $password"; echo oops >&2; exit 3"#) { link in
            let (pid, output) = try start(link, password: "secret")
            #expect(pid > 0)
            #expect(readAll(output) == "got secret\noops\n")
            #expect(link.waitForExit() == 3)
        }
    }

    @Test func startsAgainAfterExit() throws {
        try withHelper(script: "read password; echo $password") { link in
            for attempt in 1...2 {
                let (_, output) = try start(link, password: "try\(attempt)")
                #expect(readAll(output) == "try\(attempt)\n")
                #expect(link.waitForExit() == 0)
            }
        }
    }

    @Test func stopSendsSigterm() throws {
        try withHelper(script: "trap 'echo terminated; exit 0' TERM; read password; while :; do sleep 0.1; done") { link in
            let (_, output) = try start(link, password: "x")
            usleep(300_000)
            link.stop()
            #expect(link.waitForExit() == 0)
            #expect(readAll(output) == "terminated\n")
        }
    }

    @Test func refusesWrongToken() throws {
        let socketPath = FileManager.default.temporaryDirectory.appendingPathComponent("lh-\(UUID().uuidString.prefix(8)).sock").path
        let link = try HelperLink(socketPath: socketPath, helperUserID: getuid())
        Thread.detachNewThread {
            guard let socket = try? connectToSocket(at: socketPath) else { return }
            try? sendLine("hello wrong", to: socket)
            usleep(500_000)
            close(socket)
        }
        #expect(throws: LapinError.self) { try link.waitForHelper(timeout: 1) }
    }

    @Test func helperStopsOpenconnectWhenLapinIsGone() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("lh-marker-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: marker) }
        let socketPath = FileManager.default.temporaryDirectory.appendingPathComponent("lh-\(UUID().uuidString.prefix(8)).sock").path
        let link = try HelperLink(socketPath: socketPath, helperUserID: getuid())
        let token = link.token
        let helperDone = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            guard let socket = try? connectToSocket(at: socketPath) else {
            helperDone.signal()
            return
        }
            try? sendLine("hello \(token)", to: socket)
            runHelper(socket: socket, arguments: ["/bin/sh", "-c", "trap 'touch \(marker); exit 0' TERM; read p; while :; do sleep 0.1; done"])
            helperDone.signal()
        }
        try link.waitForHelper(timeout: 5)
        let (_, output) = try start(link, password: "x")
        usleep(300_000)
        link.disconnect()
        #expect(helperDone.wait(timeout: .now() + 10) == .success)
        close(output)
        #expect(FileManager.default.fileExists(atPath: marker))
    }
}

struct LogSinkTests {
    private func withLogFile(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lapin-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory.appendingPathComponent("work.log"))
    }

    private func write(_ text: String, to descriptor: Int32) {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
    }

    @Test func timestampsLinesAndCopiesToAttached() throws {
        try withLogFile { url in
            let attached = try makePipe()
            let sink = try LogSink(url: url, attachedTo: attached.write)
            write("first line\nsecond ", to: sink.input)
            write("part\nno newline", to: sink.input)
            close(sink.input)
            sink.waitUntilDone(timeout: 5)
            let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
            #expect(lines.count == 3)
            #expect(lines[0].hasSuffix(" first line"))
            #expect(lines[1].hasSuffix(" second part"))
            #expect(lines[2].hasSuffix(" no newline"))
            #expect(lines[0].range(of: #"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d "#, options: .regularExpression) != nil)
            #expect(String(decoding: FileHandle(fileDescriptor: attached.read).readDataToEndOfFile(), as: UTF8.self) == "first line\nsecond part\nno newline")
        }
    }

    @Test func rotatesPastLimit() throws {
        try withLogFile { url in
            let sink = try LogSink(url: url, maxBytes: 200)
            for index in 1...10 { write("line \(index) with some padding text\n", to: sink.input) }
            close(sink.input)
            sink.waitUntilDone(timeout: 5)
            let current = try String(contentsOf: url, encoding: .utf8)
            let previous = try String(contentsOf: URL(fileURLWithPath: url.path + ".1"), encoding: .utf8)
            #expect(current.utf8.count <= 200)
            #expect(current.hasSuffix("line 10 with some padding text\n"))
            #expect(!previous.isEmpty)
        }
    }

    @Test func detachStopsCopying() throws {
        try withLogFile { url in
            let attached = try makePipe()
            let sink = try LogSink(url: url, attachedTo: attached.write)
            write("before\n", to: sink.input)
            usleep(200_000)
            sink.detach()
            write("after\n", to: sink.input)
            close(sink.input)
            sink.waitUntilDone(timeout: 5)
            #expect(String(decoding: FileHandle(fileDescriptor: attached.read).readDataToEndOfFile(), as: UTF8.self) == "before\n")
            #expect(try String(contentsOf: url, encoding: .utf8).contains("after"))
        }
    }
}
