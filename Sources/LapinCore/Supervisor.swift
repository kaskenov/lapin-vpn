import Foundation

// Background mode: a detached lapin can't use sudo, which needs a terminal and keys its cached
// credentials to it. So `lapin up -d` starts a root helper with sudo in the foreground, and the
// detached lapin asks the helper to start and stop openconnect over a Unix socket.
//
// The helper only ever runs the openconnect command line it was started with (and the user saw
// sudo ask for), and only does two things: `start`, with openconnect's stdin and stdout/stderr
// passed along, and `stop`. It exits when the detached lapin closes the socket, stopping
// openconnect first. Passwords, the keychain, and hooks stay with the user's lapin.
//
// Protocol, one line per message:
//   helper -> lapin: `hello <token>` (the token lapin passed on the helper's stdin, through sudo)
//   lapin -> helper: `start` with two descriptors attached, `stop`
//   helper -> lapin: `started <pid>`, `failed <reason>`, `exited <status>`

/// The socket a profile's detached lapin listens on for its helper.
public func helperSocketURL(named name: String) -> URL {
    configDirectory.appendingPathComponent(".\(name).sock")
}

private func socketAddress(_ path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard bytes.count < capacity else {
        throw LapinError("Socket path is too long (\(bytes.count) bytes, at most \(capacity - 1)): \(path)")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: bytes)
        buffer[bytes.count] = 0
    }
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    return address
}

/// A listening socket only the current user can connect to. A stale socket file is replaced.
public func listenOnSocket(at path: String) throws -> Int32 {
    var address = try socketAddress(path)
    unlink(path)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw LapinError("Could not create socket: \(String(cString: strerror(errno)))") }
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    let oldMask = umask(0o077)
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    umask(oldMask)
    guard bound == 0, listen(descriptor, 4) == 0 else {
        let reason = String(cString: strerror(errno))
        close(descriptor)
        throw LapinError("Could not listen on \(path): \(reason)")
    }
    return descriptor
}

public func connectToSocket(at path: String) throws -> Int32 {
    var address = try socketAddress(path)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw LapinError("Could not create socket: \(String(cString: strerror(errno)))") }
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else {
        let reason = String(cString: strerror(errno))
        close(descriptor)
        throw LapinError("Could not connect to \(path): \(reason)")
    }
    return descriptor
}

/// Accepts one connection, or nil after `timeout` seconds.
public func acceptConnection(on listener: Int32, timeout: TimeInterval) -> Int32? {
    var poller = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
    let deadline = Date().addingTimeInterval(timeout)
    while true {
        let remaining = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
        let ready = poll(&poller, 1, remaining)
        if ready < 0, errno == EINTR { continue }
        guard ready > 0 else { return nil }
        let connection = accept(listener, nil, nil)
        if connection < 0, errno == EINTR { continue }
        guard connection >= 0 else { return nil }
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        return connection
    }
}

/// The user id of the process on the other end of a Unix socket.
public func peerUserID(of descriptor: Int32) -> uid_t? {
    var uid: uid_t = 0
    var gid: gid_t = 0
    return getpeereid(descriptor, &uid, &gid) == 0 ? uid : nil
}

// Control messages (`struct cmsghdr` followed by the descriptors), laid out by hand because
// Swift doesn't import the CMSG_* macros. Darwin aligns them to 4 bytes.
private let controlHeaderSize = (MemoryLayout<cmsghdr>.size + 3) & ~3

/// Sends `line` plus a newline, with `descriptors` attached (SCM_RIGHTS).
public func sendLine(_ line: String, to socket: Int32, descriptors: [Int32] = []) throws {
    var bytes = Array((line + "\n").utf8)
    var control = [UInt8](repeating: 0, count: descriptors.isEmpty ? 0 : controlHeaderSize + descriptors.count * MemoryLayout<Int32>.size)
    if !descriptors.isEmpty {
        control.withUnsafeMutableBytes { buffer in
            var header = cmsghdr()
            header.cmsg_len = socklen_t(buffer.count)
            header.cmsg_level = SOL_SOCKET
            header.cmsg_type = SCM_RIGHTS
            buffer.storeBytes(of: header, as: cmsghdr.self)
            for (index, descriptor) in descriptors.enumerated() {
                buffer.storeBytes(of: descriptor, toByteOffset: controlHeaderSize + index * MemoryLayout<Int32>.size, as: Int32.self)
            }
        }
    }
    let sent = bytes.withUnsafeMutableBytes { data -> Int in
        control.withUnsafeMutableBytes { controlBuffer -> Int in
            var vector = iovec(iov_base: data.baseAddress, iov_len: data.count)
            return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                var message = msghdr()
                message.msg_iov = vectorPointer
                message.msg_iovlen = 1
                if !descriptors.isEmpty {
                    message.msg_control = controlBuffer.baseAddress
                    message.msg_controllen = socklen_t(controlBuffer.count)
                }
                var result: Int
                repeat { result = sendmsg(socket, &message, 0) } while result < 0 && errno == EINTR
                return result
            }
        }
    }
    guard sent == bytes.count else {
        throw LapinError("Could not send to the root helper: \(sent < 0 ? String(cString: strerror(errno)) : "short write")")
    }
}

/// Reads newline-terminated messages from a socket, with any descriptors sent along.
public final class LineReader {
    private let socket: Int32
    private var buffer: [UInt8] = []
    private var pendingDescriptors: [Int32] = []

    public init(socket: Int32) { self.socket = socket }

    /// The next line without its newline and the descriptors that came with it; nil at end of input.
    public func next() -> (line: String, descriptors: [Int32])? {
        while true {
            if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = String(decoding: buffer[..<newline], as: UTF8.self)
                buffer.removeSubrange(...newline)
                defer { pendingDescriptors = [] }
                return (line, pendingDescriptors)
            }
            guard receive() else { return nil }
        }
    }

    private func receive() -> Bool {
        var data = [UInt8](repeating: 0, count: 4096)
        var control = [UInt8](repeating: 0, count: controlHeaderSize + 8 * MemoryLayout<Int32>.size)
        let count = data.withUnsafeMutableBytes { dataBuffer -> Int in
            control.withUnsafeMutableBytes { controlBuffer -> Int in
                var vector = iovec(iov_base: dataBuffer.baseAddress, iov_len: dataBuffer.count)
                return withUnsafeMutablePointer(to: &vector) { vectorPointer in
                    var message = msghdr()
                    message.msg_iov = vectorPointer
                    message.msg_iovlen = 1
                    message.msg_control = controlBuffer.baseAddress
                    message.msg_controllen = socklen_t(controlBuffer.count)
                    var result: Int
                    repeat { result = recvmsg(socket, &message, 0) } while result < 0 && errno == EINTR
                    if result > 0, message.msg_controllen >= socklen_t(controlHeaderSize) {
                        let header = controlBuffer.load(as: cmsghdr.self)
                        if header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_RIGHTS {
                            let count = (Int(header.cmsg_len) - controlHeaderSize) / MemoryLayout<Int32>.size
                            for index in 0..<count {
                                let descriptor = controlBuffer.load(fromByteOffset: controlHeaderSize + index * MemoryLayout<Int32>.size, as: Int32.self)
                                _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
                                pendingDescriptors.append(descriptor)
                            }
                        }
                    }
                    return result
                }
            }
        }
        guard count > 0 else { return false }
        buffer += data[..<count]
        return true
    }
}

/// A random token for the helper to prove it was started by this `lapin up`.
public func makeToken() -> String {
    var bytes = [UInt8](repeating: 0, count: 16)
    arc4random_buf(&bytes, bytes.count)
    return bytes.map { String(format: "%02x", $0) }.joined()
}

/// The root helper's loop: starts and stops `arguments` (openconnect's full command line) as the
/// connected lapin asks, and returns when lapin closes the socket, after stopping openconnect.
public func runHelper(socket: Int32, arguments: [String]) {
    let lock = NSLock()
    var child: pid_t = 0
    let childExited = DispatchSemaphore(value: 0)

    func reply(_ line: String) {
        lock.withLock { _ = try? sendLine(line, to: socket) }
    }

    let reader = LineReader(socket: socket)
    while let (line, descriptors) = reader.next() {
        defer { descriptors.forEach { close($0) } }
        switch line {
        case "start":
            guard descriptors.count == 2 else {
                reply("failed expected stdin and output descriptors")
                continue
            }
            guard lock.withLock({ child }) == 0 else {
                reply("failed openconnect is already running")
                continue
            }
            do {
                let pid = try spawn(arguments[0], Array(arguments.dropFirst()), standardInput: descriptors[0], standardOutput: descriptors[1], standardError: descriptors[1])
                lock.withLock { child = pid }
                reply("started \(pid)")
                Thread.detachNewThread {
                    let status = waitForExit(pid)
                    lock.withLock { child = 0 }
                    reply("exited \(status)")
                    childExited.signal()
                }
            } catch {
                reply("failed \(error)")
            }
        case "stop":
            let pid = lock.withLock { child }
            if pid > 0 { kill(pid, SIGTERM) }
        default:
            continue
        }
    }

    // lapin is gone (exited, crashed, or killed): don't leave the tunnel up without it.
    let pid = lock.withLock { child }
    guard pid > 0 else { return }
    kill(pid, SIGTERM)
    if childExited.wait(timeout: .now() + 30) == .timedOut {
        kill(pid, SIGKILL)
        _ = childExited.wait(timeout: .now() + 5)
    }
}

/// The detached lapin's side: waits for the helper, then starts and stops openconnect through it.
public final class HelperLink {
    public let socketPath: String
    public let token = makeToken()
    private var listener: Int32
    private var connection: Int32 = -1
    private let messages = DispatchQueue(label: "lapin.helper-link")
    private var received: [String] = []
    private let arrived = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var closed = false
    private let helperUserID: uid_t

    /// `helperUserID` is root except in tests.
    public init(socketPath: String, helperUserID: uid_t = 0) throws {
        self.socketPath = socketPath
        self.helperUserID = helperUserID
        listener = try listenOnSocket(at: socketPath)
    }

    deinit {
        if listener >= 0 {
            close(listener)
            unlink(socketPath)
        }
        if connection >= 0 { close(connection) }
    }

    /// Whether the helper is still there to start openconnect.
    public var isConnected: Bool { lock.withLock { connection >= 0 && !closed } }

    /// Waits for the helper to connect and present the token; other connections are refused.
    public func waitForHelper(timeout: TimeInterval) throws {
        defer {
            close(listener)
            listener = -1
            unlink(socketPath)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let candidate = acceptConnection(on: listener, timeout: deadline.timeIntervalSinceNow) else { break }
            let reader = LineReader(socket: candidate)
            // The helper runs as root; anything else on this socket is not the helper.
            if peerUserID(of: candidate) == helperUserID, let hello = reader.next(), hello.line == "hello \(token)" {
                connection = candidate
                Thread.detachNewThread { self.readMessages(reader) }
                return
            }
            close(candidate)
        }
        throw LapinError("The root helper didn't start.")
    }

    private func readMessages(_ reader: LineReader) {
        while let (line, descriptors) = reader.next() {
            descriptors.forEach { close($0) }
            lock.withLock { received.append(line) }
            arrived.signal()
        }
        lock.withLock { closed = true }
        arrived.signal()
    }

    /// The next message from the helper, or nil once it's gone.
    private func nextMessage() -> String? {
        while true {
            let message = lock.withLock { () -> String?? in
                if !received.isEmpty { return .some(received.removeFirst()) }
                return closed ? .some(nil) : nil
            }
            if let message { return message }
            arrived.wait()
        }
    }

    /// Starts openconnect with the given stdin and stdout/stderr; returns its pid.
    public func start(standardInput: Int32, output: Int32) throws -> pid_t {
        guard isConnected else { throw HelperGone() }
        try sendLine("start", to: connection, descriptors: [standardInput, output])
        while let message = nextMessage() {
            if message.hasPrefix("started "), let pid = pid_t(message.dropFirst("started ".count)) { return pid }
            if message.hasPrefix("failed ") { throw LapinError("The root helper couldn't start openconnect: \(message.dropFirst("failed ".count))") }
        }
        throw HelperGone()
    }

    /// Waits for the running openconnect to exit and returns its exit status; 1 if the helper is gone.
    public func waitForExit() -> Int32 {
        while let message = nextMessage() {
            if message.hasPrefix("exited "), let status = Int32(message.dropFirst("exited ".count)) { return status }
        }
        return 1
    }

    /// Closes the connection; the helper stops openconnect if it's running, and exits.
    public func disconnect() {
        lock.withLock {
            if connection >= 0 { shutdown(connection, SHUT_RDWR) }
        }
    }

    /// Asks the helper to end the running openconnect (SIGTERM), as Ctrl+C would.
    public func stop() {
        guard isConnected else { return }
        try? sendLine("stop", to: connection)
    }
}

/// The root helper is gone, so openconnect can't be started again without sudo.
public struct HelperGone: Error, CustomStringConvertible {
    public init() {}
    public var description: String { "the root helper is gone" }
}
