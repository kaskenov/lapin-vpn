import Foundation
import Testing
import LapinCore

struct StaleHostsTests {
    let entries = vpnSliceEntries(inHosts: sampleHosts)

    @Test func entriesOfGoneInterfacesAreStale() {
        let stale = staleHostsEntries(entries, lapinInterfaces: ["utun5"], allLapinInterfacesKnown: true, interfaceExists: { $0 == "utun5" })
        #expect(stale.map(\.entry.address) == ["10.9.9.9"])
        #expect(stale.first?.interfaceExists == false)
    }

    @Test func existingInterfaceOfNoLapinProfileIsStale() {
        let stale = staleHostsEntries(entries, lapinInterfaces: ["utun3"], allLapinInterfacesKnown: true, interfaceExists: { _ in true })
        #expect(stale.map(\.entry.address) == ["10.120.10.2", "10.123.0.110"])
        #expect(stale.allSatisfy { $0.interfaceExists })
    }

    @Test func neverTouchesTunnelsThatAreUp() {
        let stale = staleHostsEntries(entries, lapinInterfaces: ["utun5", "utun3"], allLapinInterfacesKnown: true, interfaceExists: { _ in true })
        #expect(stale.isEmpty)
    }

    @Test func keepsExistingInterfacesWhileAnyLapinInterfaceIsUnknown() {
        let stale = staleHostsEntries(entries, lapinInterfaces: [], allLapinInterfacesKnown: false, interfaceExists: { $0 == "utun5" })
        #expect(stale.map(\.entry.address) == ["10.9.9.9"])
    }

    @Test func removingStaleLinesKeepsTheRest() {
        let stale = staleHostsEntries(entries, lapinInterfaces: ["utun5"], allLapinInterfacesKnown: true, interfaceExists: { $0 == "utun5" })
        let updated = removingLines(Set(stale.map(\.entry.line)), from: sampleHosts)
        #expect(updated == sampleHosts.replacingOccurrences(of: "10.9.9.9 old.example.com alias.example.com\t\t# vpn-slice-utun3 AUTOCREATED\n", with: ""))
    }
}

struct ReplaceHostsFileTests {
    func temporaryFile(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lapin-test-hosts-\(UUID().uuidString)")
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test func replacesContentsInPlace() throws {
        let url = try temporaryFile("a\nb\n")
        defer { try? FileManager.default.removeItem(at: url) }
        let inode = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        try replaceHostsFile(original: "a\nb\n", updated: "a\n", path: url.path, asRoot: false)
        let contents = try String(contentsOf: url, encoding: .utf8)
        let inodeAfter = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        #expect(contents == "a\n")
        #expect(inodeAfter == inode)
    }

    @Test func refusesWhenFileChangedMeanwhile() throws {
        let url = try temporaryFile("a\nb\nnew\n")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: LapinError.self) {
            try replaceHostsFile(original: "a\nb\n", updated: "a\n", path: url.path, asRoot: false)
        }
        let contents = try String(contentsOf: url, encoding: .utf8)
        #expect(contents == "a\nb\nnew\n")
    }
}
