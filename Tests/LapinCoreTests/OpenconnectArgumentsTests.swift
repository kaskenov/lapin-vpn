import Foundation
import Testing
import LapinCore

func decodeProfile(_ extra: String = "") throws -> Profile {
    let json = """
    {
      "gateway": "vpn.example.com", "username": "user",
      "keychainService": "lapin.test", "keychainAccount": "user",
      "routes": ["10.0.0.0/8"], "hosts": []\(extra.isEmpty ? "" : ", " + extra)
    }
    """
    return try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
}

/// Writes the profile to the config directory under a unique name, for tests that need `loadProfile`.
func withSavedProfile(_ extra: String, _ body: (String) throws -> Void) throws {
    let name = "lapin-test-\(UUID().uuidString.prefix(8))"
    let url = try profileURL(named: name)
    try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: url) }
    let json = """
    {
      "gateway": "vpn.example.com", "username": "user",
      "keychainService": "lapin.test", "keychainAccount": "user",
      "routes": ["10.0.0.0/8"], "hosts": []\(extra.isEmpty ? "" : ", " + extra)
    }
    """
    try Data(json.utf8).write(to: url)
    try body(name)
}

struct OpenconnectArgumentsTests {
    @Test func basicCommandLine() throws {
        let arguments = openconnectArguments(for: try decodeProfile(), named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin")
        #expect(arguments.first == defaultOpenconnectPath)
        #expect(arguments.contains("--passwd-on-stdin"))
        #expect(arguments.last == "vpn.example.com")
        #expect(!arguments.contains { $0.hasPrefix("--certificate") })
    }

    @Test func certificateAndKeyComeBeforeExtraArgumentsAndHost() throws {
        let profile = try decodeProfile(#""certificate": "/tmp/cert.pem", "certificateKey": "~/key.pem", "openconnectArguments": ["--no-dtls"]"#)
        let arguments = openconnectArguments(for: profile, named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(Array(arguments.suffix(4)) == ["--certificate=/tmp/cert.pem", "--sslkey=\(home)/key.pem", "--no-dtls", "vpn.example.com"])
    }

    @Test func hipReportRunsAsUser() throws {
        let arguments = openconnectArguments(for: try decodeProfile(), named: "work", hipReport: "/x/hip.sh", user: "me", lapinPath: "/bin/lapin")
        #expect(arguments.contains("--csd-wrapper=/x/hip.sh"))
        #expect(arguments.contains("--csd-user=me"))
    }

    @Test func scriptIsVpnSliceWithoutDomains() throws {
        let arguments = openconnectArguments(for: try decodeProfile(), named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin")
        let script = arguments[arguments.firstIndex(of: "-s")! + 1]
        #expect(script == "\(shellQuote(defaultVpnSlicePath)) '10.0.0.0/8'")
    }

    @Test func domainsRunVpnSliceThroughLapin() throws {
        let profile = try decodeProfile(#""domains": ["Corp.Example.com."]"#)
        let arguments = openconnectArguments(for: profile, named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin")
        let script = arguments[arguments.firstIndex(of: "-s")! + 1]
        #expect(script == "'/bin/lapin' '__vpnc-script' 'work' 'corp.example.com' '--' \(shellQuote(defaultVpnSlicePath)) '10.0.0.0/8'")
    }

    @Test func systemDnsForGatewayIsPassedAsExclude() throws {
        let profile = try decodeProfile(#""domains": ["example.com"], "systemDnsForGateway": true"#)
        let arguments = openconnectArguments(for: profile, named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin")
        let script = arguments[arguments.firstIndex(of: "-s")! + 1]
        #expect(script == "'/bin/lapin' '__vpnc-script' 'work' 'example.com' '--exclude' 'vpn.example.com' '--' \(shellQuote(defaultVpnSlicePath)) '10.0.0.0/8'")
    }

    @Test func excludeModeBuildsFullTunnelWithBypasses() throws {
        let profile = try decodeProfile(#""splitMode": "exclude", "excludeRoutes": ["192.168.0.0/16"], "excludeHosts": ["printer.local"], "excludeDomains": ["youtube.com"]"#)
        let arguments = openconnectArguments(
            for: profile, named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin",
            resolve: { host in
                switch host {
                case "printer.local": return ["10.0.0.50"]
                case "youtube.com": return ["1.2.3.4", "2001:db8::1"]
                default: return []
                }
            }
        )
        let script = arguments[arguments.firstIndex(of: "-s")! + 1]
        let vpnSlice = shellQuote(defaultVpnSlicePath)
        #expect(script == "'/bin/lapin' '__vpnc-script' 'work' '--exclude' 'youtube.com' '--' \(vpnSlice) '--route-internal' '--route-splits' '--no-host-names' '0.0.0.0/0' '::/0' '%192.168.0.0/16' '%10.0.0.50' '%1.2.3.4' '%2001:db8::1'")
    }

    @Test func excludeModeWithoutDnsSkipsVpncScript() throws {
        let profile = try decodeProfile(#""splitMode": "exclude", "excludeRoutes": ["10.0.0.0/8"]"#)
        let arguments = openconnectArguments(for: profile, named: "work", hipReport: nil, user: "me", lapinPath: "/bin/lapin", resolve: { _ in [] })
        let script = arguments[arguments.firstIndex(of: "-s")! + 1]
        #expect(script == "\(shellQuote(defaultVpnSlicePath)) '--route-internal' '--route-splits' '--no-host-names' '0.0.0.0/0' '::/0' '%10.0.0.0/8'")
    }
}

struct CertificateValidationTests {
    @Test func rejectsMissingCertificateFile() throws {
        try withSavedProfile(#""certificate": "/no/such/cert.pem""#) { name in
            #expect(throws: LapinError.self) { try loadProfile(named: name) }
        }
    }

    @Test func rejectsKeyWithoutCertificate() throws {
        try withSavedProfile(#""certificateKey": "/etc/hosts""#) { name in
            #expect(throws: LapinError.self) { try loadProfile(named: name) }
        }
    }

    @Test func acceptsReadableFiles() throws {
        try withSavedProfile(#""certificate": "/etc/hosts", "certificateKey": "/etc/hosts""#) { name in
            let profile = try loadProfile(named: name)
            #expect(profile.resolvedCertificate == "/etc/hosts")
        }
    }

    @Test func expandsTilde() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(expandingTilde("~/bin/up.sh") == "\(home)/bin/up.sh")
        #expect(expandingTilde("/abs/path") == "/abs/path")
    }
}
