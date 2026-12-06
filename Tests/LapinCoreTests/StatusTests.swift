import Foundation
import Testing
import LapinCore

let sampleNetstat = """
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                 en0
default            link#26            UCSIg               utun5
10                 192.168.1.1        UGSc                  en0
10.20/16           link#26            UCS                 utun5
10.120.10.2        link#26            UHS                 utun5
127                127.0.0.1          UCS                   lo0
128.0/1            link#25            USc                 utun8
192.168.1          link#11            UCS                   en0      !
192.168.1.1/32     link#11            UCS                   en0      !
192.168.1.60       3a:f:33:44:1f:a6   UHLWI                 en0    386

Internet6:
Destination                             Gateway                                 Flags               Netif Expire
default                                 fe80::%utun0                            UGcIg               utun0
::1                                     ::1                                     UHL                   lo0
fd00:20::/32                            link#26                                 UCS                 utun5
fe80::%lo0/64                           fe80::1%lo0                             UcI                   lo0
"""

let sampleHosts = """
##
# Host Database
##
127.0.0.1\tlocalhost
::1             localhost
10.120.10.2 dns0.utun5\t\t# vpn-slice-utun5 AUTOCREATED
10.123.0.110 stage-gitlab.example.com\t\t# vpn-slice-utun5 AUTOCREATED
10.9.9.9 old.example.com alias.example.com\t\t# vpn-slice-utun3 AUTOCREATED
10.1.1.1 manual.example.com # my note

"""

struct RoutingTableTests {
    let table = parseRoutingTable(sampleNetstat)

    @Test func parsesShortenedIPv4Destinations() {
        #expect(table.contains(RouteEntry(destination: Network("10.0.0.0/8")!, flags: "UGSc", interface: "en0")))
        #expect(table.contains(RouteEntry(destination: Network("10.20.0.0/16")!, flags: "UCS", interface: "utun5")))
        #expect(table.contains(RouteEntry(destination: Network("192.168.1.0/24")!, flags: "UCS", interface: "en0")))
        #expect(table.contains(RouteEntry(destination: Network("128.0.0.0/1")!, flags: "USc", interface: "utun8")))
        #expect(table.contains(RouteEntry(destination: Network("10.120.10.2/32")!, flags: "UHS", interface: "utun5")))
    }

    @Test func parsesIPv6AndDropsScope() {
        #expect(table.contains(RouteEntry(destination: Network("fd00:20::/32")!, flags: "UCS", interface: "utun5")))
        #expect(table.contains(RouteEntry(destination: Network("fe80::/64")!, flags: "UcI", interface: "lo0")))
        #expect(table.contains { $0.destination == Network("::/0")! && $0.interface == "utun0" })
    }

    @Test func skipsHeaders() {
        #expect(table.count == 14)
    }

    @Test func longestPrefixWins() {
        #expect(route(for: Network("10.20.0.0/16")!, in: table)?.interface == "utun5")
        #expect(route(for: Network("10.20.5.6")!, in: table)?.interface == "utun5")
        #expect(route(for: Network("10.30.0.0/16")!, in: table)?.interface == "en0")
        #expect(route(for: Network("10.120.10.2")!, in: table)?.interface == "utun5")
    }

    @Test func ignoresInterfaceScopedRoutes() {
        #expect(route(for: Network("8.8.8.8")!, in: table)?.interface == "en0")
        #expect(route(for: Network("2001:db8::1")!, in: table) == nil)
    }

    @Test func routeMustContainTheWholeSubnet() {
        // 10.0.0.0/7 is wider than 10/8, so only a /7-or-shorter route covers it.
        #expect(route(for: Network("10.0.0.0/7")!, in: table)?.interface == "en0")
        #expect(route(for: Network("10.0.0.0/7")!, in: table)?.destination.prefixLength == 0)
    }
}

struct HostsFileTests {
    @Test func findsTaggedLines() {
        let entries = vpnSliceEntries(inHosts: sampleHosts)
        #expect(entries == [
            HostsEntry(line: 5, address: "10.120.10.2", names: ["dns0.utun5"], interface: "utun5"),
            HostsEntry(line: 6, address: "10.123.0.110", names: ["stage-gitlab.example.com"], interface: "utun5"),
            HostsEntry(line: 7, address: "10.9.9.9", names: ["old.example.com", "alias.example.com"], interface: "utun3"),
        ])
    }

    @Test func removesLinesByteForByte() {
        let text = "a\r\nb\n\nc\td # vpn-slice-utun3 AUTOCREATED\ne\n"
        #expect(removingLines([3], from: text) == "a\r\nb\n\ne\n")
        #expect(removingLines([], from: text) == text)
    }

    @Test func removesLastLineWithoutTrailingNewline() {
        #expect(removingLines([1], from: "a\nb") == "a")
    }
}

struct SessionStateTests {
    @Test func roundTrips() throws {
        let state = SessionState(
            pid: 42,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sessionStartedAt: Date(timeIntervalSince1970: 1_800_003_600),
            reconnects: 2,
            interface: "utun4"
        )
        #expect(SessionState.decode(try state.encoded()) == state)
    }

    @Test func recorderWritesCountsReconnectsAndRemoves() throws {
        let name = "lapin-test-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let profile = try JSONDecoder().decode(Profile.self, from: Data(profileTemplate(named: name).utf8))
        let recorder = SessionRecorder(name: name, profile: profile)
        defer { try? FileManager.default.removeItem(at: stateURL(named: name)) }

        recorder.sessionStarting()
        let first = try #require(SessionState.decode(Data(contentsOf: stateURL(named: name))))
        #expect(first.pid == getpid())
        #expect(first.reconnects == 0)
        #expect(first.interface == nil)

        recorder.sessionStarting()
        #expect(SessionState.decode(try Data(contentsOf: stateURL(named: name)))?.reconnects == 1)

        recorder.remove()
        #expect(!FileManager.default.fileExists(atPath: stateURL(named: name).path))
    }

    @Test func ignoresGarbage() {
        #expect(SessionState.decode(Data("not json".utf8)) == nil)
    }

    @Test func staleStateFileIsIgnored() throws {
        let name = "lapin-test-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let state = SessionState(pid: 1, startedAt: Date(), sessionStartedAt: Date(), interface: "utun9")
        try state.encoded().write(to: stateURL(named: name))
        defer { try? FileManager.default.removeItem(at: stateURL(named: name)) }
        #expect(readSessionState(named: name) == nil)
    }
}

struct ProfileStatusTests {
    func profile(routes: [String], hosts: [String]) throws -> Profile {
        let json = """
        {
          "gateway": "vpn.example.com", "username": "user",
          "keychainService": "lapin.test", "keychainAccount": "user",
          "routes": [\(routes.joined(separator: ","))], "hosts": [\(hosts.joined(separator: ","))]
        }
        """
        return try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
    }

    let routes = parseRoutingTable(sampleNetstat)
    let hosts = vpnSliceEntries(inHosts: sampleHosts)

    @Test func verifiesRoutesAndHostsThroughTheTunnel() throws {
        let profile = try profile(routes: [#""10.20.0.0/16""#], hosts: [#""stage-gitlab.example.com""#])
        let state = SessionState(pid: 7, startedAt: Date(), sessionStartedAt: Date(), interface: "utun5")
        let status = profileStatus(
            named: "work", profile: profile, state: state, routes: routes, hosts: hosts,
            interfaceExists: { _ in true }, interfaceAddress: { _ in "192.168.250.2" }
        )
        #expect(status.interface == "utun5")
        #expect(status.address == "192.168.250.2")
        #expect(status.routes == [RouteStatus(route: "10.20.0.0/16", interface: "utun5", ok: true)])
        #expect(status.hosts.map(\.names) == [["dns0.utun5"], ["stage-gitlab.example.com"]])
        #expect(status.hosts.map(\.ok) == [true, false])
        #expect(status.missingHosts.isEmpty)
        #expect(!status.verified)
    }

    @Test func reportsRouteOutsideTheTunnelAndMissingHost() throws {
        let profile = try profile(routes: [#""10.30.0.0/16""#], hosts: [#""jira.example.com""#])
        let state = SessionState(pid: 7, startedAt: Date(), sessionStartedAt: Date(), interface: "utun5")
        let status = profileStatus(
            named: "work", profile: profile, state: state, routes: routes, hosts: [],
            interfaceExists: { _ in true }, interfaceAddress: { _ in nil }
        )
        #expect(status.routes == [RouteStatus(route: "10.30.0.0/16", interface: "en0", ok: false)])
        #expect(status.missingHosts == ["jira.example.com"])
        #expect(!status.verified)
    }

    @Test func interfaceNotDetectedYet() throws {
        // No matching routes/hosts and no resolver signal → still unknown.
        let profile = try profile(routes: [#""10.99.0.0/16""#], hosts: [])
        let state = SessionState(pid: 7, startedAt: Date(), sessionStartedAt: Date(), interface: nil)
        let status = profileStatus(
            named: "work", profile: profile, state: state, routes: routes, hosts: hosts,
            interfaceExists: { _ in true }, interfaceAddress: { _ in nil }
        )
        #expect(status.interface == nil)
        #expect(!status.verified)
    }

    @Test func infersInterfaceWithoutStateFile() throws {
        let profile = try profile(routes: [], hosts: [#""stage-gitlab.example.com""#])
        let status = profileStatus(
            named: "work", profile: profile, state: nil, routes: routes, hosts: hosts,
            interfaceExists: { _ in true }, interfaceAddress: { _ in nil }
        )
        #expect(status.interface == "utun5")
        #expect(status.pid == nil)
    }

    @Test func detectionOnlyConsidersNewInterfaces() throws {
        let profile = try profile(routes: [#""10.20.0.0/16""#], hosts: [])
        #expect(detectTunnelInterface(for: profile, routes: routes, hosts: hosts, candidates: ["utun5"]) == "utun5")
        #expect(detectTunnelInterface(for: profile, routes: routes, hosts: hosts, candidates: ["utun9"]) == nil)
    }

    @Test func domainsOnlyProfilesUseResolverFiles() throws {
        let profile = try decodeProfile(#""domains": ["corp.com"], "routes": [], "hosts": []"#)
        #expect(
            detectTunnelInterface(
                for: profile, named: "work", routes: [], hosts: [], candidates: ["utun5"],
                resolverFile: { domain in
                    domain == "corp.com"
                        ? .lapin(ResolverFile(domain: domain, profile: "work", interface: "utun5", nameservers: ["10.0.0.2"]))
                        : .missing
                }
            ) == "utun5"
        )
        #expect(
            detectTunnelInterface(
                for: profile, named: "work", routes: [], hosts: [], candidates: ["utun9"],
                resolverFile: { _ in
                    .lapin(ResolverFile(domain: "corp.com", profile: "work", interface: "utun5", nameservers: ["10.0.0.2"]))
                }
            ) == nil
        )
    }

    @Test func nilInterfaceInStateStillFallsBackToDetection() throws {
        let profile = try profile(routes: [#""10.20.0.0/16""#], hosts: [])
        let state = SessionState(pid: 7, startedAt: Date(), sessionStartedAt: Date(), interface: nil)
        let status = profileStatus(
            named: "work", profile: profile, state: state, routes: routes, hosts: hosts,
            interfaceExists: { _ in true }, interfaceAddress: { _ in nil }
        )
        #expect(status.interface == "utun5")
    }

    @Test func jsonHasSchemaVersionAndNulls() throws {
        let json = try prettyJSON(StatusReport(profiles: [ProfileStatus(name: "work", connected: false)]))
        #expect(json.contains(#""schemaVersion": 1"#))
        #expect(json.contains(#""interface": null"#))
        #expect(json.contains(#""verified": false"#))
    }
}
