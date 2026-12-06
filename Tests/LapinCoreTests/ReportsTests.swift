import Foundation
import Testing
import LapinCore

private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

struct ExitCodeTests {
    @Test func errorKindsMapToDocumentedCodes() {
        #expect(LapinError("x").exitCode == 1)
        #expect(LapinError("x", kind: .usage).exitCode == 2)
        #expect(LapinError("x", kind: .needsInput("password")).exitCode == 3)
        #expect(LapinError("x", kind: .notConnected).exitCode == 4)
    }

    @Test func errorReportNamesMissingInput() throws {
        let report = try object(ErrorReport(LapinError("No saved password", kind: .needsInput("password"))))
        #expect(report["schemaVersion"] as? Int == 1)
        let error = try #require(report["error"] as? [String: Any])
        #expect(error["code"] as? String == "needs_input")
        #expect(error["input"] as? String == "password")
        #expect(error["message"] as? String == "No saved password")
    }

    @Test func errorReportKeepsNullInput() throws {
        let error = try #require(try object(ErrorReport(LapinError("bad", kind: .usage)))["error"] as? [String: Any])
        #expect(error["code"] as? String == "usage")
        #expect(error["input"] is NSNull)
    }
}

struct ReportEncodingTests {
    @Test func listEntryWritesNullsForInvalidProfile() throws {
        var entry = ProfileListEntry(name: "broken", connected: false)
        entry.error = "Invalid config"
        let encoded = try object(entry)
        #expect(Set(encoded.keys) == ["name", "gateway", "username", "password", "connected", "background", "error"])
        #expect(encoded["gateway"] is NSNull)
        #expect(encoded["password"] is NSNull)
        #expect(encoded["error"] as? String == "Invalid config")
    }

    @Test func listReportHasSchemaVersion() throws {
        var entry = ProfileListEntry(name: "work", connected: true)
        entry.gateway = "vpn.example.com"
        entry.username = "me"
        entry.password = .command
        let encoded = try object(ProfileListReport(profiles: [entry]))
        #expect(encoded["schemaVersion"] as? Int == 1)
        let first = try #require((encoded["profiles"] as? [[String: Any]])?.first)
        #expect(first["password"] as? String == "command")
        #expect(first["connected"] as? Bool == true)
    }

    @Test func showReportWrapsResolvedProfile() throws {
        let encoded = try object(ShowReport(name: "work", profile: ResolvedProfile(try decodeProfile())))
        #expect(encoded["schemaVersion"] as? Int == 1)
        #expect(encoded["name"] as? String == "work")
        let profile = try #require(encoded["profile"] as? [String: Any])
        #expect(profile["gateway"] as? String == "vpn.example.com")
        #expect(profile["passwordCommand"] is NSNull)
    }

    @Test func doctorReportCountsSectionsAndProfiles() throws {
        let profile = DoctorProfileReport(
            name: "work", gateway: "me@vpn.example.com", configOK: true, passwordSaved: false,
            passwordFromCommand: false, connected: false, notes: ["no keychain password"],
            findings: [.warn("no keychain password")]
        )
        let report = DoctorReport(
            sections: [DoctorSection(title: "Sudo", checks: [.ok("cached"), .fail("broken")])],
            profiles: [profile]
        )
        #expect(report.failures == 1)
        #expect(report.warnings == 1)

        let encoded = try object(report)
        #expect(encoded["ok"] as? Bool == false)
        let section = try #require((encoded["sections"] as? [[String: Any]])?.first)
        #expect(section["title"] as? String == "Sudo")
        #expect((section["checks"] as? [[String: Any]])?.map { $0["status"] as? String } == ["ok", "fail"])
        let first = try #require((encoded["profiles"] as? [[String: Any]])?.first)
        #expect(first["password"] as? String == "none")
        #expect(first["valid"] as? Bool == true)
        #expect(first["background"] as? Bool == false)
        #expect(first["connected"] as? Bool == false)
    }

    @Test func connectedIsNotAWarningFinding() {
        let profile = DoctorProfileReport(
            name: "work", gateway: "me@vpn.example.com", configOK: true, passwordSaved: true,
            passwordFromCommand: false, connected: true, background: true, notes: [], findings: []
        )
        #expect(profile.statusLabel == "connected (background)")
        let report = DoctorReport(sections: [], profiles: [profile])
        #expect(report.warnings == 0)
        #expect(report.failures == 0)
    }

    @Test func doctorReportHidesGatewayOfInvalidProfile() throws {
        let profile = DoctorProfileReport(
            name: "broken", gateway: "—", configOK: false, passwordSaved: false,
            passwordFromCommand: false, connected: false, notes: [], findings: [.fail("Invalid config")]
        )
        let first = try #require((try object(DoctorReport(sections: [], profiles: [profile]))["profiles"] as? [[String: Any]])?.first)
        #expect(first["gateway"] is NSNull)
        #expect(first["password"] is NSNull)
    }
}
