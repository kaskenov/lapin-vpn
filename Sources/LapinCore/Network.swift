import Foundation

/// An IPv4 or IPv6 subnet parsed from CIDR notation; a bare address is treated as a single host.
public struct Network: Equatable {
    public let bytes: [UInt8]
    public let prefixLength: Int

    public init?(_ string: String) {
        let parts = string.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let address = String(parts[0])
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if inet_pton(AF_INET, address, &ipv4) == 1 {
            bytes = withUnsafeBytes(of: &ipv4) { Array($0) }
        } else if inet_pton(AF_INET6, address, &ipv6) == 1 {
            bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
        } else {
            return nil
        }
        let maxLength = bytes.count * 8
        if parts.count == 2 {
            guard let length = Int(parts[1]), (0...maxLength).contains(length) else { return nil }
            prefixLength = length
        } else {
            prefixLength = maxLength
        }
    }

    /// Two subnets overlap when they agree on every bit of the shorter prefix.
    public func overlaps(_ other: Network) -> Bool {
        guard bytes.count == other.bytes.count else { return false }
        var remaining = min(prefixLength, other.prefixLength)
        for (lhs, rhs) in zip(bytes, other.bytes) where remaining > 0 {
            let mask: UInt8 = remaining >= 8 ? 0xFF : 0xFF << (8 - remaining)
            if lhs & mask != rhs & mask { return false }
            remaining -= 8
        }
        return true
    }

    /// Whether every address in `other` is also in this subnet.
    public func contains(_ other: Network) -> Bool {
        prefixLength <= other.prefixLength && overlaps(other)
    }
}
