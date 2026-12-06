import Foundation
import Testing
import LapinCore

struct KeychainServiceRewriteTests {
    @Test func replacesOnlyTheValueAndKeepsFormatting() throws {
        let text = """
        {
          "gateway": "vpn.example.com",
          "keychainService" :  "lapin.work",
          "keychainAccount": "me"
        }

        """
        let expected = text.replacingOccurrences(of: "\"lapin.work\"", with: "\"lapin.client\"")
        #expect(try settingKeychainService("lapin.client", in: text) == expected)
    }

    @Test func handlesEscapedQuotesInOldValue() throws {
        let text = #"{"keychainService": "odd \"name\"", "gateway": "h"}"#
        #expect(try settingKeychainService("lapin.new", in: text) == #"{"keychainService": "lapin.new", "gateway": "h"}"#)
    }

    @Test func escapesNewValue() throws {
        let rewritten = try settingKeychainService(#"lapin.a"b"#, in: #"{"keychainService": "x"}"#)
        let object = try JSONSerialization.jsonObject(with: Data(rewritten.utf8)) as? [String: Any]
        #expect(object?["keychainService"] as? String == #"lapin.a"b"#)
    }

    @Test func addsMissingKeyByReserializing() throws {
        let rewritten = try settingKeychainService("lapin.new", in: #"{"gateway": "h"}"#)
        let object = try JSONSerialization.jsonObject(with: Data(rewritten.utf8)) as? [String: Any]
        #expect(object?["keychainService"] as? String == "lapin.new")
        #expect(object?["gateway"] as? String == "h")
    }

    @Test func defaultServiceFollowsName() {
        #expect(defaultKeychainService(named: "client") == "lapin.client")
    }
}

struct CopyRenameTests {
    func writeProfile(named name: String) throws -> URL {
        let url = try profileURL(named: name)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let json = """
        {
          "gateway": "vpn.example.com",
          "username": "user",
          "keychainService": "lapin.\(name)",
          "keychainAccount": "lapin-test-account-\(UUID().uuidString)",
          "routes": ["10.0.0.0/8"],
          "hosts": []
        }

        """
        try Data(json.utf8).write(to: url)
        return url
    }

    func uniqueName() -> String { "lapin-test-\(UUID().uuidString.prefix(8))" }

    @Test func rejectsCommandNamesAsTarget() throws {
        let source = uniqueName()
        let url = try writeProfile(named: source)
        defer { try? FileManager.default.removeItem(at: url) }
        for command in ["show", "copy", "rename", "list"] {
            #expect(throws: LapinError.self) { try copyProfile(from: source, to: command) }
        }
    }

    @Test func rejectsExistingTarget() throws {
        let (source, target) = (uniqueName(), uniqueName())
        let sourceURL = try writeProfile(named: source)
        let targetURL = try writeProfile(named: target)
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: targetURL)
        }
        #expect(throws: LapinError.self) { try copyProfile(from: source, to: target) }
    }

    @Test func copyRewritesKeychainService() throws {
        let (source, target) = (uniqueName(), uniqueName())
        let sourceURL = try writeProfile(named: source)
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: profileURL(named: target))
        }
        #expect(try copyProfile(from: source, to: target) == .noneSaved)
        #expect(try loadProfile(named: target).keychainService == "lapin.\(target)")
        #expect(try loadProfile(named: source).keychainService == "lapin.\(source)")
    }

    @Test func renameRemovesSource() throws {
        let (source, target) = (uniqueName(), uniqueName())
        let sourceURL = try writeProfile(named: source)
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: profileURL(named: target))
        }
        try renameProfile(from: source, to: target)
        #expect(!FileManager.default.fileExists(atPath: sourceURL.path))
        #expect(try loadProfile(named: target).keychainService == "lapin.\(target)")
    }
}

struct ResolvedProfileTests {
    @Test func fillsInDefaults() throws {
        let json = #"""
        {
          "gateway": "vpn.example.com", "username": "user",
          "keychainService": "lapin.test", "keychainAccount": "user",
          "routes": ["10.0.0.0/8"], "hosts": ["jira.example.com"],
          "protocol": "anyconnect", "keepAlive": {}
        }
        """#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        let output = try ResolvedProfile(profile).json()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        #expect(object["protocol"] as? String == "anyconnect")
        #expect(object["reconnect"] as? Bool == true)
        #expect(object["openconnectPath"] as? String == defaultOpenconnectPath)
        #expect(object["hipReport"] is NSNull)
        #expect(object["openconnectArguments"] as? [String] == [])
        let keepAlive = object["keepAlive"] as? [String: Any]
        #expect(keepAlive?["host"] as? String == "jira.example.com")
        #expect(keepAlive?["intervalMinutes"] as? Int == 5)
    }
}

struct PrettyJSONTests {
    struct Sample: Encodable {
        let name = "a/b \"c\""
        let empty: [String] = []
        let list = [1, 2]
        let flag = true
        let none: String? = nil

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .name)
            try container.encode(empty, forKey: .empty)
            try container.encode(list, forKey: .list)
            try container.encode(flag, forKey: .flag)
            try container.encode(none, forKey: .none)
        }

        enum CodingKeys: String, CodingKey { case name, empty, list, flag, none }
    }

    @Test func formatsReadably() throws {
        #expect(try prettyJSON(Sample()) == """
        {
          "empty": [],
          "flag": true,
          "list": [
            1,
            2
          ],
          "name": "a/b \\"c\\"",
          "none": null
        }
        """)
    }
}
