import Foundation

/// `lapin status --json`. Bump `schemaVersion` only for changes that break existing readers;
/// adding keys is not one.
public struct StatusReport: Encodable {
    public let schemaVersion = 1
    public let profiles: [ProfileStatus]

    public init(profiles: [ProfileStatus]) { self.profiles = profiles }

    private enum CodingKeys: String, CodingKey { case schemaVersion, profiles }
}

public struct RouteStatus: Encodable, Equatable {
    /// The route as written in the profile.
    public let route: String
    /// The interface macOS sends that subnet through, or nil if no route matches.
    public let interface: String?
    public let ok: Bool

    public init(route: String, interface: String?, ok: Bool) {
        self.route = route
        self.interface = interface
        self.ok = ok
    }
}

public struct HostStatus: Encodable, Equatable {
    public let address: String
    public let names: [String]
    /// The interface macOS sends traffic for `address` through.
    public let interface: String?
    public let ok: Bool

    public init(address: String, names: [String], interface: String?, ok: Bool) {
        self.address = address
        self.names = names
        self.interface = interface
        self.ok = ok
    }
}

public struct ProfileStatus: Encodable {
    public let name: String
    public let connected: Bool
    /// Set when the profile couldn't be loaded.
    public var error: String?
    public var pid: Int32?
    public var startedAt: Date?
    public var sessionStartedAt: Date?
    public var reconnects: Int?
    /// Started with `lapin up -d`.
    public var background: Bool?
    /// "otp" while the connection waits for `lapin otp`; nil otherwise.
    public var needsInput: String?
    /// The tunnel interface; nil while it's still coming up.
    public var interface: String?
    public var address: String?
    public var routes: [RouteStatus] = []
    /// `/etc/hosts` entries vpn-slice added for the tunnel interface.
    public var hosts: [HostStatus] = []
    /// Profile hosts with no vpn-slice entry for the tunnel interface.
    public var missingHosts: [String] = []

    public init(name: String, connected: Bool) {
        self.name = name
        self.connected = connected
    }

    /// Connected, with every route, host entry, and profile host going through the tunnel.
    public var verified: Bool {
        connected && error == nil && interface != nil
            && routes.allSatisfy(\.ok) && hosts.allSatisfy(\.ok) && missingHosts.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case name, connected, error, pid, startedAt, sessionStartedAt, reconnects, background, needsInput
        case interface, address, routes, hosts, missingHosts, verified
    }

    // Unknown values are written as null rather than left out, so readers can rely on every key.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(connected, forKey: .connected)
        try container.encode(error, forKey: .error)
        try container.encode(pid, forKey: .pid)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(sessionStartedAt, forKey: .sessionStartedAt)
        try container.encode(reconnects, forKey: .reconnects)
        try container.encode(background, forKey: .background)
        try container.encode(needsInput, forKey: .needsInput)
        try container.encode(interface, forKey: .interface)
        try container.encode(address, forKey: .address)
        try container.encode(routes, forKey: .routes)
        try container.encode(hosts, forKey: .hosts)
        try container.encode(missingHosts, forKey: .missingHosts)
        try container.encode(verified, forKey: .verified)
    }
}

/// Builds the status of one connected profile from the routing table and `/etc/hosts`.
/// Without a state file (a session started by lapin 0.4 or older), the interface is inferred.
public func profileStatus(
    named name: String,
    profile: Profile,
    state: SessionState?,
    routes: [RouteEntry],
    hosts: [HostsEntry],
    interfaceExists: (String) -> Bool = interfaceExists,
    interfaceAddress: (String) -> String? = interfaceAddress
) -> ProfileStatus {
    var status = ProfileStatus(name: name, connected: true)
    status.pid = state?.pid
    status.startedAt = state?.startedAt
    status.sessionStartedAt = state?.sessionStartedAt
    status.reconnects = state?.reconnects
    status.background = state.map { $0.background ?? false }
    status.needsInput = FileManager.default.fileExists(atPath: otpSocketURL(named: name).path) ? "otp" : nil

    let interface = state.map { $0.interface.flatMap { interfaceExists($0) ? $0 : nil } }
        ?? detectTunnelInterface(for: profile, routes: routes, hosts: hosts, candidates: nil)
    status.interface = interface
    status.address = interface.flatMap(interfaceAddress)

    status.routes = profile.routes.map { written in
        let routed = Network(written).flatMap { route(for: $0, in: routes) }?.interface
        return RouteStatus(route: written, interface: routed, ok: interface != nil && routed == interface)
    }
    guard let interface else {
        status.missingHosts = profile.hosts
        return status
    }
    let tunnelHosts = hosts.filter { $0.interface == interface }
    status.hosts = tunnelHosts.map { entry in
        let routed = Network(entry.address).flatMap { route(for: $0, in: routes) }?.interface
        return HostStatus(address: entry.address, names: entry.names, interface: routed, ok: routed == interface)
    }
    let listed = Set(tunnelHosts.flatMap(\.names).map { $0.lowercased() })
    status.missingHosts = profile.hosts.filter { !listed.contains($0.lowercased()) }
    return status
}

/// Status of the given profiles, reading the routing table and `/etc/hosts` once.
public func currentStatus(of names: [String]) -> StatusReport {
    let routes = readRoutingTable()
    let hosts = vpnSliceEntries(inHosts: readHostsFile())
    let profiles = names.map { name -> ProfileStatus in
        guard isConnected(named: name) else { return ProfileStatus(name: name, connected: false) }
        do {
            let profile = try loadProfile(named: name)
            return profileStatus(named: name, profile: profile, state: readSessionState(named: name), routes: routes, hosts: hosts)
        } catch {
            var status = ProfileStatus(name: name, connected: true)
            status.error = "\(error)"
            return status
        }
    }
    return StatusReport(profiles: profiles)
}
