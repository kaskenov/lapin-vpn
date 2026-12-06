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

/// Why a domain doesn't resolve through the tunnel.
public enum DomainProblem: String, Encodable {
    /// No resolver file (the gateway may have sent no DNS servers).
    case missing
    /// Another program's resolver file.
    case foreign
    /// Another connected profile's resolver file.
    case profile
    /// Written for another tunnel interface.
    case interface
    /// A DNS server isn't routed through the tunnel.
    case route
}

public struct DomainStatus: Encodable, Equatable {
    public let domain: String
    /// The DNS servers in lapin's resolver file for the domain; empty without one.
    public let nameservers: [String]
    /// Why the resolver file isn't right; nil when it is.
    public let problem: DomainProblem?
    /// Gateway (or other) name with Mac DNS via `systemDnsForGateway`: should not use the VPN's DNS.
    public let excluded: Bool
    public var ok: Bool { problem == nil }

    public init(domain: String, nameservers: [String], problem: DomainProblem?, excluded: Bool = false) {
        self.domain = domain
        self.nameservers = nameservers
        self.problem = problem
        self.excluded = excluded
    }

    private enum CodingKeys: String, CodingKey { case domain, nameservers, ok, problem, excluded }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(domain, forKey: .domain)
        try container.encode(nameservers, forKey: .nameservers)
        try container.encode(ok, forKey: .ok)
        try container.encode(problem, forKey: .problem)
        try container.encode(excluded, forKey: .excluded)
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
    /// The profile's `domains` and their resolver files.
    public var domains: [DomainStatus] = []

    public init(name: String, connected: Bool) {
        self.name = name
        self.connected = connected
    }

    /// Connected, with every route, host entry, and profile host going through the tunnel.
    public var verified: Bool {
        connected && error == nil && interface != nil
            && routes.allSatisfy(\.ok) && hosts.allSatisfy(\.ok) && missingHosts.isEmpty && domains.allSatisfy(\.ok)
    }

    private enum CodingKeys: String, CodingKey {
        case name, connected, error, pid, startedAt, sessionStartedAt, reconnects, background, needsInput
        case interface, address, routes, hosts, missingHosts, domains, verified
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
        try container.encode(domains, forKey: .domains)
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
    interfaceAddress: (String) -> String? = interfaceAddress,
    resolverFile: (String) -> ResolverFileState = { resolverFileState(for: $0) }
) -> ProfileStatus {
    var status = ProfileStatus(name: name, connected: true)
    status.pid = state?.pid
    status.startedAt = state?.startedAt
    status.sessionStartedAt = state?.sessionStartedAt
    status.reconnects = state?.reconnects
    status.background = state.map { $0.background ?? false }
    status.needsInput = FileManager.default.fileExists(atPath: otpSocketURL(named: name).path) ? "otp" : nil

    // A state file with `interface: null` must still fall through to detection (Optional.some(nil)
    // would otherwise stop the `??` chain).
    let interface = state.flatMap(\.interface).flatMap { interfaceExists($0) ? $0 : nil }
        ?? detectTunnelInterface(for: profile, named: name, routes: routes, hosts: hosts, candidates: nil)
    status.interface = interface
    status.address = interface.flatMap(interfaceAddress)

    func domainStatus(_ domain: String, excluded: Bool) -> DomainStatus {
        guard case .lapin(let file) = resolverFile(domain) else {
            return DomainStatus(
                domain: domain, nameservers: [],
                problem: resolverFile(domain) == .foreign ? .foreign : .missing, excluded: excluded
            )
        }
        let problem: DomainProblem?
        if file.profile != name {
            problem = .profile
        } else if file.interface != interface {
            problem = .interface
        } else if excluded {
            // Mac-DNS names must not use nameservers routed through the tunnel.
            problem = file.nameservers.contains(where: {
                Network($0).flatMap { route(for: $0, in: routes) }?.interface == interface
            }) ? .route : nil
        } else if !file.nameservers.allSatisfy({ Network($0).flatMap { route(for: $0, in: routes) }?.interface == interface }) {
            problem = .route
        } else {
            problem = nil
        }
        return DomainStatus(domain: domain, nameservers: file.nameservers, problem: problem, excluded: excluded)
    }

    switch profile.resolvedSplitMode {
    case .include:
        status.routes = profile.routes.map { written in
            let routed = Network(written).flatMap { route(for: $0, in: routes) }?.interface
            return RouteStatus(route: written, interface: routed, ok: interface != nil && routed == interface)
        }
        status.domains = profile.resolvedVpnDnsDomains.map { domainStatus($0, excluded: false) }
            + profile.resolvedMacDnsDomains.map { domainStatus($0, excluded: true) }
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
    case .exclude:
        var routeStatuses: [RouteStatus] = []
        if let defaultV4 = Network("0.0.0.0/0") {
            let routed = route(for: defaultV4, in: routes)?.interface
            routeStatuses.append(RouteStatus(
                route: "0.0.0.0/0", interface: routed, ok: interface != nil && routed == interface
            ))
        }
        for written in profile.resolvedExcludeRoutes {
            let routed = Network(written).flatMap { route(for: $0, in: routes) }?.interface
            // Bypass: traffic for the exclude must not go through the tunnel.
            routeStatuses.append(RouteStatus(
                route: "%\(written)", interface: routed,
                ok: interface != nil && routed != nil && routed != interface
            ))
        }
        status.routes = routeStatuses
        status.domains = profile.resolvedMacDnsDomains.map { domainStatus($0, excluded: true) }
        status.hosts = []
        status.missingHosts = []
    }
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
