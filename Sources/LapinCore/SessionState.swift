import Foundation

/// What a running `lapin connect` records about itself in `~/.config/lapin/.<profile>.state`.
/// The file is removed on exit; one left behind by a crash is ignored because the lock isn't held.
public struct SessionState: Codable, Equatable {
    public var pid: Int32
    /// When lapin started connecting.
    public var startedAt: Date
    /// When the current openconnect session started (differs from `startedAt` after a reconnect).
    public var sessionStartedAt: Date
    public var reconnects: Int
    /// The tunnel interface (`utun4`), once lapin has seen it come up.
    public var interface: String?
    /// Started with `lapin up -d`; nil in files written by lapin 0.6 and older.
    public var background: Bool?

    public init(pid: Int32, startedAt: Date, sessionStartedAt: Date, reconnects: Int = 0, interface: String? = nil, background: Bool = false) {
        self.pid = pid
        self.startedAt = startedAt
        self.sessionStartedAt = sessionStartedAt
        self.reconnects = reconnects
        self.interface = interface
        self.background = background
    }

    public static func decode(_ data: Data) -> SessionState? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SessionState.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }
}

public func stateURL(named name: String) -> URL {
    configDirectory.appendingPathComponent(".\(name).state")
}

/// The state of a connected profile; nil if it isn't connected or the file is missing or unreadable.
public func readSessionState(named name: String) -> SessionState? {
    guard isConnected(named: name), let data = try? Data(contentsOf: stateURL(named: name)) else { return nil }
    return SessionState.decode(data)
}

/// Keeps the state file of the running connection up to date. Thread-safe: the reconnect loop
/// and the interface-detection timer both call it.
public final class SessionRecorder {
    private let name: String
    private let profile: Profile
    private let lock = NSLock()
    private var state: SessionState
    private var interfacesBeforeSession: Set<String> = []
    private var hasStartedSession = false

    /// Called on a background queue once per session, when its tunnel interface has come up.
    public var onTunnelUp: ((String) -> Void)?

    public init(name: String, profile: Profile, background: Bool = false) {
        self.name = name
        self.profile = profile
        let now = Date()
        state = SessionState(pid: getpid(), startedAt: now, sessionStartedAt: now, background: background)
    }

    /// Call right before starting openconnect.
    public func sessionStarting() {
        lock.withLock {
            if hasStartedSession { state.reconnects += 1 }
            hasStartedSession = true
            state.sessionStartedAt = Date()
            state.interface = nil
            interfacesBeforeSession = tunnelInterfaces()
            save()
        }
    }

    /// Records the tunnel interface once a new utun interface carries the profile's routes or hosts.
    public func detectInterfaceIfNeeded() {
        let baseline: Set<String>? = lock.withLock { state.interface == nil ? interfacesBeforeSession : nil }
        guard let baseline else { return }
        let candidates = tunnelInterfaces().subtracting(baseline)
        guard !candidates.isEmpty else { return }
        guard let interface = detectTunnelInterface(
            for: profile, named: name, routes: readRoutingTable(), hosts: vpnSliceEntries(inHosts: readHostsFile()),
            candidates: candidates
        ) else { return }
        let isNew = lock.withLock { () -> Bool in
            guard state.interface == nil else { return false }
            state.interface = interface
            save()
            return true
        }
        if isNew { onTunnelUp?(interface) }
    }

    public func remove() {
        lock.withLock { try? FileManager.default.removeItem(at: stateURL(named: name)) }
    }

    private func save() {
        try? state.encoded().write(to: stateURL(named: name), options: .atomic)
    }
}

/// The utun interface that carries the profile: the one vpn-slice tagged the profile's hosts with in
/// `/etc/hosts`, else the one the profile's first matching route goes through, else the interface
/// named in lapin's `/etc/resolver` files for this profile (domains-only profiles). In exclude mode,
/// the default route on a new utun. With `candidates`, only those interfaces count.
public func detectTunnelInterface(
    for profile: Profile,
    named name: String? = nil,
    routes: [RouteEntry],
    hosts: [HostsEntry],
    candidates: Set<String>?,
    resolverFile: (String) -> ResolverFileState = { resolverFileState(for: $0) }
) -> String? {
    func allowed(_ interface: String) -> Bool {
        interface.hasPrefix("utun") && (candidates?.contains(interface) ?? true)
    }
    switch profile.resolvedSplitMode {
    case .exclude:
        for destination in ["0.0.0.0/0", "::/0"].compactMap(Network.init) {
            if let entry = route(for: destination, in: routes), allowed(entry.interface) {
                return entry.interface
            }
        }
        if let sole = candidates, sole.count == 1, let interface = sole.first, allowed(interface) {
            return interface
        }
        return nil
    case .include:
        let wanted = Set(profile.hosts.map { $0.lowercased() })
        for entry in hosts where allowed(entry.interface) && entry.names.contains(where: { wanted.contains($0.lowercased()) }) {
            return entry.interface
        }
        for subnet in profile.routes.compactMap(Network.init) {
            if let entry = route(for: subnet, in: routes), allowed(entry.interface) {
                return entry.interface
            }
        }
        // Domains-only profiles have no hosts/routes for vpn-slice to tag; the resolver file
        // records TUNDEV when __vpnc-script runs.
        if let name {
            for domain in profile.resolvedVpnDnsDomains + profile.resolvedMacDnsDomains {
                if case .lapin(let file) = resolverFile(domain), file.profile == name, allowed(file.interface) {
                    return file.interface
                }
            }
        }
        return nil
    }
}
