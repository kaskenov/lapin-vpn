import Foundation
import Testing
@testable import lapin

struct ProfileURLTests {
    @Test func rejectsEmptyName() {
        #expect(throws: LapinError.self) { try profileURL(named: "") }
    }

    @Test func rejectsPathSeparator() {
        #expect(throws: LapinError.self) { try profileURL(named: "work/extra") }
    }

    @Test func rejectsCommandName() {
        #expect(throws: LapinError.self) { try profileURL(named: "doctor") }
    }

    @Test func acceptsValidName() throws {
        let url = try profileURL(named: "work")
        #expect(url.lastPathComponent == "work.json")
    }
}

struct ProfileArgumentTests {
    @Test func positionalProfile() throws {
        #expect(try profileArgument(from: ["falcon"]) == "falcon")
    }

    @Test func configEqualsForm() throws {
        #expect(try profileArgument(from: ["--config=work"]) == "work")
    }

    @Test func configSeparateFlag() throws {
        #expect(try profileArgument(from: ["--config", "work"]) == "work")
    }

    @Test func shortConfigFlag() throws {
        #expect(try profileArgument(from: ["-c", "work"]) == "work")
    }

    @Test func emptyArguments() throws {
        #expect(try profileArgument(from: []) == nil)
    }

    @Test func rejectsTwoProfiles() {
        #expect(throws: LapinError.self) { try profileArgument(from: ["a", "b"]) }
    }

    @Test func rejectsUnknownOption() {
        #expect(throws: LapinError.self) { try profileArgument(from: ["--bogus"]) }
    }
}

struct LoadProfileTests {
    @Test func rejectsInvalidRouteInJSON() throws {
        let name = "lapin-test-\(UUID().uuidString.prefix(8))"
        let profileName = String(name)
        let url = try profileURL(named: profileName)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }

        let json = """
        {
          "host": "vpn.example.com",
          "username": "user",
          "keychainService": "lapin.test",
          "keychainAccount": "user",
          "routes": ["not-a-valid-route"],
          "hosts": []
        }
        """
        try Data(json.utf8).write(to: url)
        #expect(throws: LapinError.self) { try loadProfile(named: profileName) }
    }

    @Test func loadsValidProfile() throws {
        let name = "lapin-test-\(UUID().uuidString.prefix(8))"
        let profileName = String(name)
        let url = try profileURL(named: profileName)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }

        let json = """
        {
          "host": "vpn.example.com",
          "username": "user",
          "keychainService": "lapin.test",
          "keychainAccount": "user",
          "routes": ["10.0.0.0/8"],
          "hosts": ["internal.example.com"]
        }
        """
        try Data(json.utf8).write(to: url)
        let profile = try loadProfile(named: profileName)
        #expect(profile.host == "vpn.example.com")
        #expect(profile.routes == ["10.0.0.0/8"])
    }
}