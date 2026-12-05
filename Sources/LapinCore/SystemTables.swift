import Foundation

/// One line of `netstat -rn`.
public struct RouteEntry: Equatable {
    public let destination: Network
    public let flags: String
    public let interface: String

    public init(destination: Network, flags: String, interface: String) {
        self.destination = destination
        self.flags = flags
        self.interface = interface
    }
}

/// Parses `netstat -rn` output (both the `Internet:` and `Internet6:` sections).
///
/// netstat shortens IPv4 destinations: `10` is 10.0.0.0/8, `192.168.1` is 192.168.1.0/24, and
/// `10.20/16` is 10.20.0.0/16. IPv6 destinations may carry a `%scope`, which is dropped.
public func parseRoutingTable(_ output: String) -> [RouteEntry] {
    var entries: [RouteEntry] = []
    var ipv6 = false
    for line in output.split(separator: "\n") {
        if line.hasPrefix("Internet6:") { ipv6 = true; continue }
        if line.hasPrefix("Internet:") { ipv6 = false; continue }
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 4, fields[0] != "Destination" else { continue }
        guard let destination = parseRouteDestination(String(fields[0]), ipv6: ipv6) else { continue }
        entries.append(RouteEntry(destination: destination, flags: String(fields[2]), interface: String(fields[3])))
    }
    return entries
}

func parseRouteDestination(_ field: String, ipv6: Bool) -> Network? {
    if field == "default" { return Network(ipv6 ? "::/0" : "0.0.0.0/0") }
    let parts = field.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
    var address = String(parts[0])
    if let scope = address.firstIndex(of: "%") { address.removeSubrange(scope...) }
    let length = parts.count == 2 ? String(parts[1]) : nil

    if ipv6 || address.contains(":") {
        return Network(length.map { "\(address)/\($0)" } ?? address)
    }
    let octets = address.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...4).contains(octets.count), octets.allSatisfy({ UInt8($0) != nil }) else { return nil }
    let padded = (octets.map(String.init) + Array(repeating: "0", count: 4 - octets.count)).joined(separator: ".")
    return Network("\(padded)/\(length ?? String(octets.count * 8))")
}

/// The route macOS uses for traffic to `network`: the most specific entry that contains it.
/// Interface-scoped entries (flag `I`) only apply to traffic bound to that interface, so they're skipped.
public func route(for network: Network, in table: [RouteEntry]) -> RouteEntry? {
    var best: RouteEntry?
    for entry in table where !entry.flags.contains("I") && entry.destination.contains(network) {
        if best.map({ entry.destination.prefixLength > $0.destination.prefixLength }) ?? true {
            best = entry
        }
    }
    return best
}

/// An `/etc/hosts` line vpn-slice added, tagged `# vpn-slice-<interface> AUTOCREATED`.
public struct HostsEntry: Equatable {
    /// Index of the line in the file, counting from 0.
    public let line: Int
    public let address: String
    public let names: [String]
    public let interface: String

    public init(line: Int, address: String, names: [String], interface: String) {
        self.line = line
        self.address = address
        self.names = names
        self.interface = interface
    }
}

public func vpnSliceEntries(inHosts text: String) -> [HostsEntry] {
    let regex = try! NSRegularExpression(pattern: #"vpn-slice-(\S+) AUTOCREATED\s*$"#)
    var entries: [HostsEntry] = []
    for (index, line) in fileLines(text).enumerated() {
        guard let hash = line.firstIndex(of: "#") else { continue }
        let comment = String(line[hash...])
        guard let match = regex.firstMatch(in: comment, range: NSRange(comment.startIndex..., in: comment)),
              let interface = Range(match.range(at: 1), in: comment) else { continue }
        let fields = line[..<hash].split(whereSeparator: \.isWhitespace).map(String.init)
        guard let address = fields.first else { continue }
        entries.append(HostsEntry(line: index, address: address, names: Array(fields.dropFirst()), interface: String(comment[interface])))
    }
    return entries
}

/// The file with the given lines (0-based) removed. Everything else stays byte-for-byte.
public func removingLines(_ lines: Set<Int>, from text: String) -> String {
    fileLines(text)
        .enumerated()
        .filter { !lines.contains($0.offset) }
        .map(\.element)
        .joined(separator: "\n")
}

/// Splits on "\n" only. Swift treats "\r\n" as one Character, so splitting the String itself
/// would merge CRLF lines; a "\r" stays at the end of its line here.
func fileLines(_ text: String) -> [String] {
    text.unicodeScalars
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { String(String.UnicodeScalarView($0)) }
}

public let hostsFilePath = "/etc/hosts"

public func readHostsFile() -> String {
    (try? String(contentsOfFile: hostsFilePath, encoding: .utf8)) ?? ""
}

public func readRoutingTable() -> [RouteEntry] {
    runCapturing("/usr/sbin/netstat", ["-rn"]).map(parseRoutingTable) ?? []
}

public func interfaceExists(_ name: String) -> Bool {
    if_nametoindex(name) != 0
}

/// Names of the `utun` interfaces that exist right now.
public func tunnelInterfaces() -> Set<String> {
    guard let list = if_nameindex() else { return [] }
    defer { if_freenameindex(list) }
    var names: Set<String> = []
    var entry = list
    while entry.pointee.if_index != 0 {
        let name = String(cString: entry.pointee.if_name)
        if name.hasPrefix("utun") { names.insert(name) }
        entry += 1
    }
    return names
}

/// The interface's IPv4 address, or its first non-link-local IPv6 address.
public func interfaceAddress(_ name: String) -> String? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return nil }
    defer { freeifaddrs(list) }
    var ipv6: String?
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
        guard String(cString: entry.pointee.ifa_name) == name, let address = entry.pointee.ifa_addr else { continue }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let family = Int32(address.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6,
              getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
        else { continue }
        let text = String(cString: host)
        if family == AF_INET { return text }
        if ipv6 == nil, !text.hasPrefix("fe80:") { ipv6 = text }
    }
    return ipv6
}
