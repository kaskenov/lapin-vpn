import Foundation
import Testing
import LapinCore

/// A fresh directory standing in for `/etc/resolver`.
private func withResolverDirectory(_ body: (String) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lapin-resolver-\(UUID().uuidString.prefix(8))").path
    defer { try? FileManager.default.removeItem(atPath: directory) }
    try body(directory)
}

private func contents(of domain: String, in directory: String) -> String? {
    FileManager.default.contents(atPath: (directory as NSString).appendingPathComponent(domain)).map { String(decoding: $0, as: UTF8.self) }
}

private func write(_ text: String, as domain: String, in directory: String) throws {
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: (directory as NSString).appendingPathComponent(domain)))
}

struct DomainValidationTests {
    @Test func normalizesCaseAndTrailingDot() {
        #expect(normalizedDomain("Corp.Example.COM.") == "corp.example.com")
        #expect(normalizedDomain("corp") == "corp")
        #expect(normalizedDomain("my-corp.internal") == "my-corp.internal")
        #expect(normalizedDomain("_msdcs.corp.local") == "_msdcs.corp.local")
    }

    @Test func rejectsWhatIsNotADomain() {
        for bad in ["", ".", "*.example.com", "https://example.com", "example..com", ".example.com", "-corp.com", "corp-.com", "../etc", "a/b", "ex ample.com", String(repeating: "a", count: 64) + ".com"] {
            #expect(normalizedDomain(bad) == nil, "\(bad)")
        }
    }

    @Test func findsTheDomainAHostIsUnder() {
        #expect(domain(containing: "VPN.Corp.com", in: ["corp.com"]) == "corp.com")
        #expect(domain(containing: "corp.com", in: ["corp.com"]) == "corp.com")
        #expect(domain(containing: "notcorp.com", in: ["corp.com"]) == nil)
        #expect(domain(containing: "10.0.0.1", in: ["0.0.1"]) == nil)
    }

    @Test func sharedDomainsIgnoreCase() {
        #expect(sharedDomains(["Corp.com", "a.com"], ["corp.com.", "b.com"]) == ["corp.com"])
    }

    @Test func profileRejectsInvalidAndDuplicateDomains() throws {
        try withSavedProfile(#""domains": ["*.corp.com"]"#) { name in
            #expect(throws: LapinError.self) { try loadProfile(named: name) }
        }
        try withSavedProfile(#""domains": ["corp.com", "CORP.com"]"#) { name in
            #expect(throws: LapinError.self) { try loadProfile(named: name) }
        }
        try withSavedProfile(#""domains": ["Corp.com"]"#) { name in
            let domains = try loadProfile(named: name).resolvedDomains
            #expect(domains == ["corp.com"])
        }
    }
}

struct ResolverFileTests {
    @Test func contentsNameTheOwnerAndServers() {
        let text = resolverFileContents(profile: "work", interface: "utun5", nameservers: ["10.0.0.2", "10.0.0.3"])
        #expect(text.hasPrefix("# lapin work utun5\n"))
        #expect(text.contains("nameserver 10.0.0.2\nnameserver 10.0.0.3\n"))
        #expect(text.hasSuffix("search_order 1\n"))
        #expect(parseResolverFile(text, domain: "corp.com") == ResolverFile(domain: "corp.com", profile: "work", interface: "utun5", nameservers: ["10.0.0.2", "10.0.0.3"]))
    }

    @Test func otherFilesAreNotLapins() {
        #expect(parseResolverFile("nameserver 10.0.0.2\n", domain: "corp.com") == nil)
        #expect(parseResolverFile("# lapin\nnameserver 10.0.0.2\n", domain: "corp.com") == nil)
    }

    @Test func writesAndRemovesOnlyItsOwnFiles() throws {
        try withResolverDirectory { directory in
            try write("nameserver 1.1.1.1\n", as: "other.com", in: directory)
            let messages = writeResolverFiles(
                domains: ["corp.com", "other.com"], profile: "work", interface: "utun5", nameservers: ["10.0.0.2"],
                in: directory, isConnected: { _ in false }
            )
            #expect(messages.count == 2)
            #expect(messages.contains { $0.contains("other.com") && $0.contains("isn't lapin's") })
            #expect(contents(of: "other.com", in: directory) == "nameserver 1.1.1.1\n")
            #expect(resolverFileState(for: "corp.com", in: directory) == .lapin(ResolverFile(domain: "corp.com", profile: "work", interface: "utun5", nameservers: ["10.0.0.2"])))

            #expect(removeResolverFiles(profile: "home", in: directory).isEmpty)
            #expect(removeResolverFiles(profile: "work", in: directory) == ["corp.com"])
            #expect(resolverFileState(for: "corp.com", in: directory) == .missing)
            #expect(contents(of: "other.com", in: directory) == "nameserver 1.1.1.1\n")
        }
    }

    @Test func leavesFilesOfConnectedProfilesAndReplacesStaleOnes() throws {
        try withResolverDirectory { directory in
            try write(resolverFileContents(profile: "home", interface: "utun3", nameservers: ["192.168.0.1"]), as: "shared.com", in: directory)
            try write(resolverFileContents(profile: "old", interface: "utun2", nameservers: ["172.16.0.1"]), as: "stale.com", in: directory)
            _ = writeResolverFiles(
                domains: ["shared.com", "stale.com"], profile: "work", interface: "utun5", nameservers: ["10.0.0.2"],
                in: directory, isConnected: { $0 == "home" }
            )
            guard case .lapin(let shared) = resolverFileState(for: "shared.com", in: directory),
                  case .lapin(let stale) = resolverFileState(for: "stale.com", in: directory) else {
                Issue.record("files missing")
                return
            }
            #expect(shared.profile == "home")
            #expect(stale.profile == "work")
        }
    }

    @Test func noDnsServersWritesNothing() throws {
        try withResolverDirectory { directory in
            let messages = writeResolverFiles(domains: ["corp.com"], profile: "work", interface: "utun5", nameservers: [], in: directory, isConnected: { _ in false })
            #expect(messages.count == 1)
            #expect(resolverFileState(for: "corp.com", in: directory) == .missing)
        }
    }

    @Test func staleFilesBelongToDisconnectedProfiles() throws {
        try withResolverDirectory { directory in
            try write(resolverFileContents(profile: "work", interface: "utun5", nameservers: ["10.0.0.2"]), as: "corp.com", in: directory)
            try write(resolverFileContents(profile: "home", interface: "utun3", nameservers: ["192.168.0.1"]), as: "home.lan", in: directory)
            try write("nameserver 1.1.1.1\n", as: "other.com", in: directory)
            #expect(staleResolverFiles(in: directory, isConnected: { $0 == "home" }).map(\.domain) == ["corp.com"])
        }
    }

    @Test func staleRemovalKeepsFilesThatChangedOwner() throws {
        try withResolverDirectory { directory in
            try write(resolverFileContents(profile: "work", interface: "utun5", nameservers: ["10.0.0.2"]), as: "corp.com", in: directory)
            try write(resolverFileContents(profile: "work", interface: "utun5", nameservers: ["10.0.0.2"]), as: "dev.corp.com", in: directory)
            let stale = staleResolverFiles(in: directory, isConnected: { _ in false })
            // Reconnected on another tunnel after the check.
            try write(resolverFileContents(profile: "work", interface: "utun7", nameservers: ["10.0.0.2"]), as: "dev.corp.com", in: directory)
            #expect(try removeStaleResolverFiles(stale, in: directory, asRoot: false) == ["corp.com"])
            #expect(resolverFileState(for: "dev.corp.com", in: directory) != .missing)
        }
    }
}

struct VpncScriptTests {
    @Test func connectWritesAndDisconnectRemoves() throws {
        try withResolverDirectory { directory in
            let connect = ["reason": "connect", "TUNDEV": "utun5", "INTERNAL_IP4_DNS": "10.0.0.2 10.0.0.3", "INTERNAL_IP6_DNS": "fd00::53"]
            _ = handleVpncScript(profile: "work", domains: ["corp.com"], environment: connect, directory: directory, isConnected: { _ in false })
            guard case .lapin(let file) = resolverFileState(for: "corp.com", in: directory) else {
                Issue.record("no resolver file")
                return
            }
            #expect(file.interface == "utun5")
            #expect(file.nameservers == ["10.0.0.2", "10.0.0.3", "fd00::53"])

            _ = handleVpncScript(profile: "work", domains: ["corp.com"], environment: ["reason": "disconnect"], directory: directory, isConnected: { _ in false })
            #expect(resolverFileState(for: "corp.com", in: directory) == .missing)
        }
    }

    @Test func otherReasonsDoNothing() throws {
        try withResolverDirectory { directory in
            for reason in ["pre-init", "attempt-reconnect"] {
                let lines = handleVpncScript(
                    profile: "work", domains: ["corp.com"],
                    environment: ["reason": reason, "TUNDEV": "utun5", "INTERNAL_IP4_DNS": "10.0.0.2"],
                    directory: directory, isConnected: { _ in false }
                )
                #expect(lines.isEmpty)
            }
            #expect(resolverFileState(for: "corp.com", in: directory) == .missing)
        }
    }
}

struct DomainStatusTests {
    let routes = parseRoutingTable(sampleNetstat)

    func status(_ file: ResolverFileState) throws -> DomainStatus? {
        let profile = try decodeProfile(#""domains": ["corp.com"]"#)
        let state = SessionState(pid: 7, startedAt: Date(), sessionStartedAt: Date(), interface: "utun5")
        return profileStatus(
            named: "work", profile: profile, state: state, routes: routes, hosts: [],
            interfaceExists: { _ in true }, interfaceAddress: { _ in nil }, resolverFile: { _ in file }
        ).domains.first
    }

    @Test func okWhenTheFileIsOursAndServersGoThroughTheTunnel() throws {
        let file = ResolverFile(domain: "corp.com", profile: "work", interface: "utun5", nameservers: ["10.120.10.2"])
        #expect(try status(.lapin(file)) == DomainStatus(domain: "corp.com", nameservers: ["10.120.10.2"], problem: nil))
    }

    @Test func reportsWhyNot() throws {
        #expect(try status(.missing)?.problem == .missing)
        #expect(try status(.foreign)?.problem == .foreign)
        #expect(try status(.lapin(ResolverFile(domain: "corp.com", profile: "home", interface: "utun5", nameservers: ["10.120.10.2"])))?.problem == .profile)
        #expect(try status(.lapin(ResolverFile(domain: "corp.com", profile: "work", interface: "utun3", nameservers: ["10.120.10.2"])))?.problem == .interface)
        #expect(try status(.lapin(ResolverFile(domain: "corp.com", profile: "work", interface: "utun5", nameservers: ["192.168.1.1"])))?.problem == .route)
    }
}
