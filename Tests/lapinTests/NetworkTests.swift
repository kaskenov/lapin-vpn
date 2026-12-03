import Testing
@testable import lapin

/// CIDR parsing and overlap detection for split-tunnel routes.
struct NetworkTests {
    @Test func parsesIPv4CIDR() {
        #expect(Network("10.20.0.0/16") != nil)
        #expect(Network("10.20.0.0/16")?.prefixLength == 16)
    }

    @Test func bareIPv4IsHostRoute() {
        let network = Network("192.168.1.1")
        #expect(network != nil)
        #expect(network?.prefixLength == 32)
    }

    @Test func rejectsGarbage() {
        #expect(Network("not-an-ip") == nil)
        #expect(Network("10.0.0.0/33") == nil)
    }

    @Test func overlapNestedSubnets() {
        let parent = Network("10.0.0.0/8")!
        let child = Network("10.20.0.0/16")!
        #expect(parent.overlaps(child))
        #expect(child.overlaps(parent))
    }

    @Test func noOverlapDifferentNetworks() {
        let a = Network("10.0.0.0/16")!
        let b = Network("172.16.0.0/16")!
        #expect(!a.overlaps(b))
    }

    @Test func differentAddressFamiliesDoNotOverlap() {
        let v4 = Network("10.0.0.0/8")!
        let v6 = Network("fd00::/8")!
        #expect(!v4.overlaps(v6))
    }
}