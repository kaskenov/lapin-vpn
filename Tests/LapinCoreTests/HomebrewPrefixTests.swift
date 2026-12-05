import Testing
import LapinCore

struct HomebrewPrefixTests {
    @Test func environmentWins() {
        let prefix = HomebrewPrefix.resolve(
            environment: ["HOMEBREW_PREFIX": "/custom/brew/"],
            isExecutable: { _ in true },
            brewPrefix: { Issue.record("brew --prefix should not run"); return nil }
        )
        #expect(prefix == HomebrewPrefix(path: "/custom/brew", source: .environment))
        #expect(prefix.openconnectPath == "/custom/brew/bin/openconnect")
    }

    @Test func prefersAppleSiliconLocation() {
        let prefix = HomebrewPrefix.resolve(environment: [:], isExecutable: { _ in true }, brewPrefix: { nil })
        #expect(prefix == HomebrewPrefix(path: "/opt/homebrew", source: .standardLocation))
    }

    @Test func findsIntelLocation() {
        let prefix = HomebrewPrefix.resolve(
            environment: [:],
            isExecutable: { $0 == "/usr/local/bin/brew" },
            brewPrefix: { nil }
        )
        #expect(prefix == HomebrewPrefix(path: "/usr/local", source: .standardLocation))
        #expect(prefix.vpnSlicePath == "/usr/local/bin/vpn-slice")
        #expect(prefix.hipReportPath == "/usr/local/opt/openconnect/libexec/openconnect/hipreport.sh")
    }

    @Test func asksBrewLast() {
        let prefix = HomebrewPrefix.resolve(
            environment: ["HOMEBREW_PREFIX": ""],
            isExecutable: { _ in false },
            brewPrefix: { "/Users/me/homebrew\n" }
        )
        #expect(prefix == HomebrewPrefix(path: "/Users/me/homebrew", source: .brewCommand))
    }

    @Test func fallsBackWithoutHomebrew() {
        let prefix = HomebrewPrefix.resolve(environment: [:], isExecutable: { _ in false }, brewPrefix: { nil })
        #expect(prefix == HomebrewPrefix(path: "/opt/homebrew", source: .fallback))
    }
}
