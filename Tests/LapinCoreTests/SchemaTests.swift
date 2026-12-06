import Foundation
import Testing
import LapinCore

struct ProfileSchemaTests {
    func schema() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../schema/profile.schema.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try #require(object as? [String: Any])
    }

    func properties(_ object: [String: Any]?) -> [String: [String: Any]] {
        (object?["properties"] as? [String: [String: Any]]) ?? [:]
    }

    @Test func coversEveryProfileKey() throws {
        let properties = properties(try schema())
        for key in Profile.CodingKeys.allCases {
            let property = properties[key.rawValue]
            #expect(property != nil, "schema is missing '\(key.rawValue)'")
            #expect(property?["description"] is String, "'\(key.rawValue)' has no description")
        }
        #expect(properties["$schema"] != nil)
    }

    @Test func coversEveryKeepAliveKey() throws {
        let keepAlive = properties(try schema())["keepAlive"]
        let keepAliveProperties = properties(keepAlive)
        for key in Profile.KeepAlive.CodingKeys.allCases {
            #expect(keepAliveProperties[key.rawValue] != nil, "schema is missing 'keepAlive.\(key.rawValue)'")
        }
    }

    @Test func hasNoKeysLapinDoesNotRead() throws {
        let known = Set(Profile.CodingKeys.allCases.map(\.rawValue)).union(["$schema"])
        #expect(Set(properties(try schema()).keys) == known)
    }

    @Test func schemaIDMatchesTemplateURL() throws {
        #expect(try schema()["$id"] as? String == profileSchemaURL)
    }
}

struct UnknownKeyTests {
    @Test func templateHasNoUnknownKeys() throws {
        let data = Data(profileTemplate(named: "work").utf8)
        _ = try JSONDecoder().decode(Profile.self, from: data)
        #expect(unknownProfileKeys(in: data).isEmpty)
    }

    @Test func reportsTyposAtTopLevelAndInKeepAlive() {
        let json = #"""
        {
          "$schema": "https://example.com/schema.json",
          "gateway": "vpn.example.com", "username": "user",
          "keychainService": "lapin.test", "keychainAccount": "user",
          "routes": [], "hosts": [],
          "keepalive": {}, "keepAlive": { "interval": 3 }
        }
        """#
        #expect(unknownProfileKeys(in: Data(json.utf8)) == ["keepalive", "keepAlive.interval"])
    }
}
