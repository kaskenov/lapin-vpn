import Foundation

/// Addresses for `host` from the Mac's normal DNS (A and AAAA). Used before the tunnel is up,
/// so exclude-mode host/domain bypasses can become `%ip` arguments for vpn-slice.
public func resolveHostAddresses(_ host: String) -> [String] {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    var info: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &info) == 0, let first = info else { return [] }
    defer { freeaddrinfo(first) }

    var addresses: [String] = []
    var current: UnsafeMutablePointer<addrinfo>? = first
    while let pointer = current {
        defer { current = pointer.pointee.ai_next }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(
            pointer.pointee.ai_addr, pointer.pointee.ai_addrlen,
            &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST
        ) == 0 else { continue }
        var address = String(cString: buffer)
        if let scope = address.firstIndex(of: "%") {
            address = String(address[..<scope])
        }
        if !addresses.contains(address) {
            addresses.append(address)
        }
    }
    return addresses
}
