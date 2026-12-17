import Foundation
import Testing
import LapinCore

private let base = Data(#"{"gateway": "vpn.example.com", "username": "me", "keychainService": "s", "keychainAccount": "a", "routes": [], "hosts": []}"#.utf8)

private func set(_ key: String, _ values: [String]?, in data: Data = base) throws -> [String: Any] {
    let updated = try settingProfileKey(key, to: values, in: data)
    return try #require(JSONSerialization.jsonObject(with: updated) as? [String: Any])
}

struct SetProfileKeyTests {
    @Test func listKeysTakeAllValues() throws {
        #expect(try set("routes", ["10.0.0.0/8", "172.16.5.0/24"])["routes"] as? [String] == ["10.0.0.0/8", "172.16.5.0/24"])
        #expect(try set("hosts", [])["hosts"] as? [String] == [])
        #expect(try set("openconnectArguments", ["--no-dtls"])["openconnectArguments"] as? [String] == ["--no-dtls"])
    }

    @Test func scalarKeysAreTyped() throws {
        #expect(try set("gateway", ["vpn2.example.com"])["gateway"] as? String == "vpn2.example.com")
        #expect(try set("reconnect", ["off"])["reconnect"] as? Bool == false)
        #expect(try set("systemDnsForGateway", ["TRUE"])["systemDnsForGateway"] as? Bool == true)
        let keepAlive = try set("keepAlive.intervalMinutes", ["7"])["keepAlive"] as? [String: Any]
        #expect(keepAlive?["intervalMinutes"] as? Int == 7)
    }

    @Test func wrongValuesAreUsageErrors() {
        for (key, values) in [("reconnect", ["maybe"]), ("gateway", ["a", "b"]), ("keepAlive.intervalMinutes", ["often"]), ("bogus", ["1"]), ("keepAlive", ["x"])] {
            do {
                _ = try settingProfileKey(key, to: values, in: base)
                Issue.record("\(key) \(values) should fail")
            } catch let error as LapinError {
                #expect(error.kind == .usage)
            } catch {
                Issue.record("unexpected \(error)")
            }
        }
    }

    @Test func unsetRemovesKeyAndEmptyKeepAlive() throws {
        let withKeepAlive = try settingProfileKey("keepAlive.host", to: ["10.0.0.1"], in: base)
        #expect(try set("keepAlive.host", nil, in: withKeepAlive)["keepAlive"] == nil)
        #expect(try set("gateway", nil)["gateway"] == nil)
    }

    @Test func otherKeysAreKept() throws {
        let data = Data(#"{"$schema": "x", "gateway": "h", "custom": 1}"#.utf8)
        let object = try set("reconnect", ["on"], in: data)
        #expect(object["$schema"] as? String == "x")
        #expect(object["custom"] as? Int == 1)
    }
}

struct WriteProfileTests {
    @Test func refusesInvalidProfileAndKeepsFile() throws {
        try withSavedProfile("") { name in
            let before = try Data(contentsOf: profileURL(named: name))
            #expect(throws: LapinError.self) {
                try writeProfile(named: name, Data(#"{"gateway": 1}"#.utf8), creating: false)
            }
            #expect(try Data(contentsOf: profileURL(named: name)) == before)
        }
    }

    @Test func createRefusesExistingAndEditRefusesMissing() throws {
        try withSavedProfile("") { name in
            #expect(throws: LapinError.self) { try writeProfile(named: name, base, creating: true) }
        }
        #expect(throws: LapinError.self) { try writeProfile(named: "lapin-test-missing", base, creating: false) }
    }

    @Test func createAddsSchemaAndReportsUnknownKeys() throws {
        let name = "lapin-test-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(at: try! profileURL(named: name)) }
        let input = Data(#"{"gateway": "h", "username": "u", "keychainService": "s", "keychainAccount": "a", "routes": [], "hosts": [], "keepalive": {}}"#.utf8)
        let warnings = try writeProfile(named: name, input, creating: true)
        #expect(warnings == ["unknown key 'keepalive' in \(name).json"])
        let written = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: profileURL(named: name))) as? [String: Any])
        #expect(written["$schema"] as? String == profileSchemaURL)
    }
}

struct TakeOptionTests {
    @Test func takesSeparateAndInlineValues() throws {
        var arguments = ["work", "--from-json", "-"]
        #expect(try takeOption("--from-json", from: &arguments) == "-")
        #expect(arguments == ["work"])
        arguments = ["--from-json=p.json", "work"]
        #expect(try takeOption("--from-json", from: &arguments) == "p.json")
        #expect(arguments == ["work"])
        arguments = ["work", "--from-json"]
        #expect(throws: LapinError.self) { try takeOption("--from-json", from: &arguments) }
    }
}
