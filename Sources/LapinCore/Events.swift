import Foundation

/// A change in a connection's life, as printed by `lapin status --watch --json`.
public struct ConnectionEvent: Codable, Equatable {
    public enum Kind: String, Codable {
        /// lapin started logging in for the first time.
        case connecting
        /// The tunnel interface is up and vpn-slice has set up routes and hosts.
        case connected
        /// The session ended unexpectedly; lapin will log in again.
        case lost
        /// lapin is logging in again after `lost`.
        case reconnecting
        /// lapin stopped trying after repeated failures; `disconnected` follows.
        case gaveUp = "gave_up"
        /// lapin waits for input it can't ask for itself (`input` says what).
        case needsInput = "needs_input"
        /// lapin exited. `exitCode` is null if it ended without saying so (crash, `kill -9`).
        case disconnected
    }

    public var schemaVersion = 1
    public let event: Kind
    public let profile: String
    public let time: Date
    public var interface: String?
    public var reconnects: Int?
    /// With `needs_input`: `otp` or `password`.
    public var input: String?
    public var exitCode: Int32?

    public init(_ event: Kind, profile: String, time: Date = Date(), interface: String? = nil, reconnects: Int? = nil, input: String? = nil, exitCode: Int32? = nil) {
        self.event = event
        self.profile = profile
        self.time = time
        self.interface = interface
        self.reconnects = reconnects
        self.input = input
        self.exitCode = exitCode
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, event, profile, time, interface, reconnects, input, exitCode }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(event, forKey: .event)
        try container.encode(profile, forKey: .profile)
        try container.encode(time, forKey: .time)
        try container.encode(interface, forKey: .interface)
        try container.encode(reconnects, forKey: .reconnects)
        try container.encode(input, forKey: .input)
        try container.encode(exitCode, forKey: .exitCode)
    }

    /// One line of JSON with sorted keys, without a trailing newline.
    public func jsonLine() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    public static func decode(line: Substring) -> ConnectionEvent? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ConnectionEvent.self, from: Data(line.utf8))
    }
}

public func eventsURL(named name: String, in directory: URL = configDirectory) -> URL {
    directory.appendingPathComponent(".\(name).events")
}

/// Appends the running connection's events to `~/.config/lapin/.<profile>.events`, which is
/// started afresh by each run and kept after it ends, so `--watch` can show how it ended.
public final class EventLog {
    private let name: String
    private let lock = NSLock()

    public init(name: String) {
        self.name = name
        try? Data().write(to: eventsURL(named: name))
    }

    public func append(_ event: ConnectionEvent) {
        guard let line = try? event.jsonLine() else { return }
        let bytes = Array((line + "\n").utf8)
        lock.withLock {
            let descriptor = open(eventsURL(named: name).path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
            guard descriptor >= 0 else { return }
            _ = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            close(descriptor)
        }
    }
}

/// Follows the events files in a directory for `lapin status --watch`. Each `poll()` returns the
/// events written since the last one; a file started afresh by a new run is read from its beginning.
/// A connection whose lapin is gone without a `disconnected` event gets one with a null exit code.
public final class EventFollower {
    private let directory: URL
    private let connected: (String) -> Bool
    private var offsets: [String: Int] = [:]
    private var lastEvent: [String: ConnectionEvent.Kind] = [:]

    public init(directory: URL = configDirectory, isConnected: @escaping (String) -> Bool = { LapinCore.isConnected(named: $0) }) {
        self.directory = directory
        connected = isConnected
    }

    /// The latest event of every profile that's connected now, and marks all files as read.
    public func currentState() -> [ConnectionEvent] {
        var events: [ConnectionEvent] = []
        for (name, data) in eventFiles() {
            offsets[name] = data.count
            guard let last = parse(data).last else { continue }
            lastEvent[name] = last.event
            if connected(name), last.event != .disconnected { events.append(last) }
        }
        return events.sorted { $0.profile < $1.profile }
    }

    public func poll(now: Date = Date()) -> [ConnectionEvent] {
        var events: [ConnectionEvent] = []
        for (name, data) in eventFiles() {
            var offset = offsets[name] ?? 0
            if data.count < offset { offset = 0 }
            // Only complete lines; a line being written is read next time.
            guard let end = data[offset...].lastIndex(of: UInt8(ascii: "\n")) else { continue }
            let new = parse(data[offset...end])
            offsets[name] = end + 1
            events += new
            if let last = new.last { lastEvent[name] = last.event }
        }
        for (name, kind) in lastEvent where kind != .disconnected && !connected(name) {
            events.append(ConnectionEvent(.disconnected, profile: name, time: now))
            lastEvent[name] = .disconnected
        }
        return events
    }

    private func eventFiles() -> [(String, Data)] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.compactMap { file in
            guard file.hasPrefix("."), file.hasSuffix(".events") else { return nil }
            let name = String(file.dropFirst().dropLast(".events".count))
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(file)) else { return nil }
            return (name, data)
        }
    }

    private func parse(_ data: Data) -> [ConnectionEvent] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap(ConnectionEvent.decode(line:))
    }
}
