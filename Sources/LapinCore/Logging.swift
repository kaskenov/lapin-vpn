import Foundation

/// Where a background connection writes its output (lapin's and openconnect's).
public func logURL(named name: String) -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/lapin/\(name).log")
}

/// Copies everything written to `input` into a log file, one timestamped line at a time. When the
/// file grows past `maxBytes` it becomes `<file>.1` (replacing the previous one) and a new file is
/// started. While attached, the output is also copied unchanged to another descriptor: the
/// terminal of the `lapin up -d` that is waiting for the tunnel to come up.
public final class LogSink {
    /// Write end of the pipe the sink reads; point stdout and stderr at it.
    public let input: Int32
    private let readEnd: Int32
    private let url: URL
    private let maxBytes: Int
    private let lock = NSLock()
    private var attached: Int32?
    private var file: FileHandle?
    private var size = 0
    private let done = DispatchSemaphore(value: 0)
    private let timestamps: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    public init(url: URL, maxBytes: Int = 1_000_000, attachedTo attached: Int32? = nil) throws {
        self.url = url
        self.maxBytes = maxBytes
        self.attached = attached
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        (readEnd, input) = try makePipe()
        try openFile()
        Thread.detachNewThread { self.run() }
    }

    private func openFile() throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        size = Int(handle.seekToEndOfFile())
        file = handle
    }

    /// Stops copying to the attached descriptor and closes it.
    public func detach() {
        lock.withLock {
            if let attached { close(attached) }
            attached = nil
        }
    }

    /// Waits until everything written before all copies of `input` were closed is in the file.
    public func waitUntilDone(timeout: TimeInterval) {
        _ = done.wait(timeout: .now() + timeout)
    }

    private func run() {
        var partial: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(readEnd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            let chunk = Array(buffer[..<count])
            lock.withLock {
                if let attached, chunk.withUnsafeBytes({ write(attached, $0.baseAddress, $0.count) }) < 0 {
                    close(attached)
                    self.attached = nil
                }
            }
            partial += chunk
            while let newline = partial.firstIndex(of: UInt8(ascii: "\n")) {
                writeLine(Array(partial[..<newline]))
                partial.removeSubrange(...newline)
            }
        }
        if !partial.isEmpty { writeLine(partial) }
        detach()
        close(readEnd)
        try? file?.close()
        done.signal()
    }

    private func writeLine(_ line: [UInt8]) {
        let data = Data((timestamps.string(from: Date()) + " ").utf8) + Data(line) + Data("\n".utf8)
        if size + data.count > maxBytes, size > 0 { rotate() }
        file?.write(data)
        size += data.count
    }

    private func rotate() {
        try? file?.close()
        let previous = URL(fileURLWithPath: url.path + ".1")
        try? FileManager.default.removeItem(at: previous)
        try? FileManager.default.moveItem(at: url, to: previous)
        try? openFile()
    }
}
