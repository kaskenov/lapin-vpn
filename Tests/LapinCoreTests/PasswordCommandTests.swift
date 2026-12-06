import Foundation
import Testing
import LapinCore

struct PasswordCommandTests {
    @Test func usesFirstLineWithoutLineEnding() {
        #expect(firstLine(of: Data("secret\nsecond line\n".utf8)) == "secret")
        #expect(firstLine(of: Data("secret\r\n".utf8)) == "secret")
        #expect(firstLine(of: Data("  spaced pass  ".utf8)) == "  spaced pass  ")
        #expect(firstLine(of: Data()) == "")
    }

    @Test func runsCommandAsShell() throws {
        #expect(try runPasswordCommand("printf 'p@ss word\\nignored\\n'") == "p@ss word")
    }

    @Test func failingCommandIsAnError() {
        #expect(throws: LapinError.self) { try runPasswordCommand("echo nope; exit 3") }
    }

    @Test func emptyOutputIsAnError() {
        #expect(throws: LapinError.self) { try runPasswordCommand("printf '\\n'") }
    }
}

struct PasswordCommandProfileTests {
    func saveProfile(_ json: String) throws -> String {
        let name = "lapin-test-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: profileURL(named: name))
        return name
    }

    @Test func keychainKeysOptionalWithPasswordCommand() throws {
        let name = try saveProfile(#"{"gateway": "h", "username": "u", "routes": [], "hosts": [], "passwordCommand": "echo pw"}"#)
        defer { try? FileManager.default.removeItem(at: profileURL(named: name)) }
        let profile = try loadProfile(named: name)
        #expect(profile.keychainService == nil)
        #expect(keychainItem(for: profile) == nil)
        #expect(!hasPassword(for: profile))
    }

    @Test func keychainKeysRequiredWithoutPasswordCommand() throws {
        let name = try saveProfile(#"{"gateway": "h", "username": "u", "routes": [], "hosts": [], "keychainService": "lapin.x"}"#)
        defer { try? FileManager.default.removeItem(at: profileURL(named: name)) }
        #expect(throws: LapinError.self) { try loadProfile(named: name) }
    }

    @Test func rejectsEmptyPasswordCommand() throws {
        let name = try saveProfile(#"{"gateway": "h", "username": "u", "routes": [], "hosts": [], "passwordCommand": " "}"#)
        defer { try? FileManager.default.removeItem(at: profileURL(named: name)) }
        #expect(throws: LapinError.self) { try loadProfile(named: name) }
    }

    @Test func copyKeepsCommandProfileAsIs() throws {
        let json = #"{"gateway": "h", "username": "u", "routes": [], "hosts": [], "passwordCommand": "echo pw"}"#
        let source = try saveProfile(json)
        let target = "lapin-test-\(UUID().uuidString.prefix(8))"
        defer {
            try? FileManager.default.removeItem(at: profileURL(named: source))
            try? FileManager.default.removeItem(at: profileURL(named: target))
        }
        #expect(try copyProfile(from: source, to: target) == .usesCommand)
        let copied = try String(contentsOf: profileURL(named: target), encoding: .utf8)
        #expect(copied == json)
    }
}
