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

    @Test func rejectsZeroKeepAliveInterval() throws {
        let profileName = "lapin-test-\(UUID().uuidString.prefix(8))"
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
          "hosts": [],
          "keepAlive": { "intervalMinutes": 0 }
        }
        """
        try Data(json.utf8).write(to: url)
        #expect(throws: LapinError.self) { try loadProfile(named: profileName) }
    }
}

struct KeepAliveTests {
    func profile(routes: [String] = ["10.20.0.0/16"], hosts: [String] = [], keepAlive: String?) throws -> Profile {
        let keepAliveField = keepAlive.map { ", \"keepAlive\": \($0)" } ?? ""
        let routesJSON = routes.map { "\"\($0)\"" }.joined(separator: ",")
        let hostsJSON = hosts.map { "\"\($0)\"" }.joined(separator: ",")
        let json = """
        {
          "host": "vpn.example.com", "username": "user",
          "keychainService": "lapin.test", "keychainAccount": "user",
          "routes": [\(routesJSON)], "hosts": [\(hostsJSON)]\(keepAliveField)
        }
        """
        return try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
    }

    @Test func offWhenMissing() throws {
        #expect(try profile(keepAlive: nil).resolvedKeepAlive == nil)
    }

    @Test func explicitHostAndInterval() throws {
        let keepAlive = try profile(keepAlive: #"{ "host": "10.20.30.40", "intervalMinutes": 2 }"#).resolvedKeepAlive
        #expect(keepAlive?.host == "10.20.30.40")
        #expect(keepAlive?.intervalMinutes == 2)
    }

    @Test func defaultsToFirstHostAndFiveMinutes() throws {
        let keepAlive = try profile(hosts: ["jira.example.com", "git.example.com"], keepAlive: "{}").resolvedKeepAlive
        #expect(keepAlive?.host == "jira.example.com")
        #expect(keepAlive?.intervalMinutes == 5)
    }

    @Test func fallsBackToFirstRouteAddress() throws {
        #expect(try profile(keepAlive: "{}").resolvedKeepAlive?.host == "10.20.0.0")
    }

    @Test func noHostAvailable() throws {
        #expect(try profile(routes: [], keepAlive: "{}").resolvedKeepAlive == nil)
    }
}