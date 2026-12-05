import Foundation
import Testing
import LapinCore

private func withEventsDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lapin-events-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

private func append(_ events: [ConnectionEvent], to url: URL) throws {
    let text = try events.map { try $0.jsonLine() + "\n" }.joined()
    let handle = try FileHandle(forWritingTo: url)
    handle.seekToEndOfFile()
    handle.write(Data(text.utf8))
    try handle.close()
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

struct ConnectionEventTests {
    @Test func jsonLineHasEveryKey() throws {
        let line = try ConnectionEvent(.needsInput, profile: "work", time: start, input: "otp").jsonLine()
        let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["schemaVersion", "event", "profile", "time", "interface", "reconnects", "input", "exitCode"])
        #expect(object["event"] as? String == "needs_input")
        #expect(object["interface"] is NSNull)
        #expect(!line.contains("\n"))
    }

    @Test func roundTrips() throws {
        let event = ConnectionEvent(.gaveUp, profile: "work", time: start, reconnects: 3)
        #expect(ConnectionEvent.decode(line: Substring(try event.jsonLine())) == event)
    }
}

struct EventFollowerTests {
    @Test func reportsNewEventsOnce() throws {
        try withEventsDirectory { directory in
            let url = eventsURL(named: "work", in: directory)
            try Data().write(to: url)
            let follower = EventFollower(directory: directory, isConnected: { _ in true })
            #expect(follower.currentState().isEmpty)

            try append([ConnectionEvent(.connecting, profile: "work", time: start)], to: url)
            #expect(follower.poll().map(\.event) == [.connecting])
            #expect(follower.poll().isEmpty)

            try append([ConnectionEvent(.connected, profile: "work", time: start, interface: "utun4")], to: url)
            #expect(follower.poll().map(\.interface) == ["utun4"])
        }
    }

    @Test func currentStateShowsLatestOfConnectedProfiles() throws {
        try withEventsDirectory { directory in
            try Data().write(to: eventsURL(named: "work", in: directory))
            try Data().write(to: eventsURL(named: "old", in: directory))
            try append([ConnectionEvent(.connecting, profile: "work", time: start), ConnectionEvent(.connected, profile: "work", time: start)], to: eventsURL(named: "work", in: directory))
            try append([ConnectionEvent(.disconnected, profile: "old", time: start, exitCode: 0)], to: eventsURL(named: "old", in: directory))
            let follower = EventFollower(directory: directory, isConnected: { $0 == "work" })
            #expect(follower.currentState().map(\.event) == [.connected])
            #expect(follower.poll().isEmpty)
        }
    }

    @Test func newRunIsReadFromTheStart() throws {
        try withEventsDirectory { directory in
            let url = eventsURL(named: "work", in: directory)
            try Data().write(to: url)
            try append([ConnectionEvent(.connecting, profile: "work", time: start), ConnectionEvent(.connected, profile: "work", time: start)], to: url)
            let follower = EventFollower(directory: directory, isConnected: { _ in true })
            _ = follower.currentState()

            try Data().write(to: url)
            try append([ConnectionEvent(.connecting, profile: "work", time: start)], to: url)
            #expect(follower.poll().map(\.event) == [.connecting])
        }
    }

    @Test func partialLineWaits() throws {
        try withEventsDirectory { directory in
            let url = eventsURL(named: "work", in: directory)
            let line = try ConnectionEvent(.lost, profile: "work", time: start).jsonLine()
            try Data(line.prefix(10).utf8).write(to: url)
            let follower = EventFollower(directory: directory, isConnected: { _ in true })
            #expect(follower.poll().isEmpty)
            try Data((line + "\n").utf8).write(to: url)
            #expect(follower.poll().map(\.event) == [.lost])
        }
    }

    @Test func vanishedConnectionGetsDisconnected() throws {
        try withEventsDirectory { directory in
            let url = eventsURL(named: "work", in: directory)
            try Data().write(to: url)
            var connected = true
            let follower = EventFollower(directory: directory, isConnected: { _ in connected })
            try append([ConnectionEvent(.connected, profile: "work", time: start)], to: url)
            _ = follower.poll()

            connected = false
            let events = follower.poll(now: start)
            #expect(events.map(\.event) == [.disconnected])
            #expect(events.first?.exitCode == nil)
            #expect(follower.poll().isEmpty)
        }
    }
}
