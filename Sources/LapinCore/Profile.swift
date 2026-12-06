import Foundation

/// A VPN profile loaded from `~/.config/lapin/<profile>.json`.
public struct Profile: Decodable {
    public let gateway: String
    public let username: String
    /// Keychain item for the password; optional when `passwordCommand` is set.
    public let keychainAccount: String?
    public let keychainService: String?
    /// Subnets (CIDR) routed through the VPN.
    public let routes: [String]
    /// Exact hostnames resolved via the VPN's DNS at connect time, added to /etc/hosts and routed.
    public let hosts: [String]
    /// Domains looked up through the VPN's DNS servers while connected (`/etc/resolver`). Include mode only.
    public let domains: [String]?
    /// `"include"` (default) or `"exclude"`. Exclude uses `excludeRoutes` / `excludeHosts` / `excludeDomains`.
    public let splitMode: String?
    /// Resolve the gateway hostname via the Mac's DNS while connected (more specific `/etc/resolver` file).
    public let systemDnsForGateway: Bool?
    /// Subnets that bypass the VPN when `splitMode` is `exclude` (reserved until exclude mode ships).
    public let excludeRoutes: [String]?
    /// Hostnames that bypass the VPN when `splitMode` is `exclude` (reserved until exclude mode ships).
    public let excludeHosts: [String]?
    /// Domains that bypass the VPN when `splitMode` is `exclude` (reserved until exclude mode ships).
    public let excludeDomains: [String]?

    // Optional overrides; defaults are applied when omitted.
    public let `protocol`: String?
    public let openconnectPath: String?
    public let vpnSlicePath: String?
    /// Script that answers GlobalProtect HIP checks; "" turns it off.
    public let hipReport: String?
    /// Log in again when openconnect gives up on the session (e.g. "Cookie was rejected").
    public let reconnect: Bool?
    /// `"prompt"`: ask on the terminal for a one-time code when the server wants one after the password.
    public let mfa: String?
    /// After wake or a network change, log in again if the tunnel doesn't recover by itself.
    public let reconnectOnNetworkChange: Bool?
    /// Passed to openconnect as-is, before the gateway.
    public let openconnectArguments: [String]?
    /// Periodic ping through the tunnel so the gateway's idle timeout doesn't end the session.
    public let keepAlive: KeepAlive?
    /// Shell command whose first line of output is the VPN password, instead of the keychain.
    public let passwordCommand: String?
    /// Commands run as the user once the tunnel is up (again after each reconnect), and after it's down.
    public let onConnect: String?
    public let onDisconnect: String?
    /// macOS notifications when the connection drops, recovers, or gives up.
    public let notifications: Bool?
    /// Client certificate (PEM or PKCS#12), passed as `--certificate`.
    public let certificate: String?
    /// Private key for `certificate` when it's in a separate file, passed as `--sslkey`.
    public let certificateKey: String?

    public struct KeepAlive: Decodable {
        public let host: String?
        public let intervalMinutes: Int?

        public enum CodingKeys: String, CodingKey, CaseIterable {
            case host, intervalMinutes
        }
    }

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case gateway, username, keychainAccount, keychainService, routes, hosts
        case `protocol`, openconnectPath, vpnSlicePath, hipReport, reconnect, openconnectArguments, keepAlive
        case certificate, certificateKey, passwordCommand, notifications, onConnect, onDisconnect
        case reconnectOnNetworkChange, mfa, domains, splitMode, systemDnsForGateway
        case excludeRoutes, excludeHosts, excludeDomains
    }

    public enum SplitMode: String, CaseIterable {
        case include
        case exclude
    }

    public var resolvedProtocol: String { `protocol` ?? "gp" }
    public var resolvedOpenconnectPath: String { openconnectPath ?? defaultOpenconnectPath }
    public var resolvedVpnSlicePath: String { vpnSlicePath ?? defaultVpnSlicePath }
    public var resolvedReconnect: Bool { reconnect ?? true }
    public var resolvedNotifications: Bool { notifications ?? true }
    public var resolvedReconnectOnNetworkChange: Bool { reconnectOnNetworkChange ?? true }
    public var promptsForCode: Bool { mfa == "prompt" }
    public var resolvedSplitMode: SplitMode { SplitMode(rawValue: splitMode ?? "include") ?? .include }
    public var resolvedSystemDnsForGateway: Bool { systemDnsForGateway ?? false }
    /// `domains` in lowercase without trailing dots; invalid entries are rejected when loading.
    public var resolvedDomains: [String] { (domains ?? []).compactMap(normalizedDomain) }
    public var resolvedExcludeRoutes: [String] { excludeRoutes ?? [] }
    public var resolvedExcludeHosts: [String] { excludeHosts ?? [] }
    public var resolvedExcludeDomains: [String] { (excludeDomains ?? []).compactMap(normalizedDomain) }
    /// Gateway hostname when `systemDnsForGateway` is on; used for the more-specific Mac DNS resolver file.
    public var resolvedSystemDnsNames: [String] {
        guard resolvedSystemDnsForGateway, Network(gateway) == nil, let name = normalizedDomain(gateway) else { return [] }
        return [name]
    }
    /// Domains that get Mac DNS resolver files while connected (gateway and/or exclude-mode domains).
    public var resolvedMacDnsDomains: [String] {
        switch resolvedSplitMode {
        case .include:
            return resolvedSystemDnsNames
        case .exclude:
            var names = resolvedExcludeDomains
            for name in resolvedSystemDnsNames where !names.contains(name) {
                names.append(name)
            }
            return names
        }
    }
    /// Include-mode `domains` that use VPN DNS; empty in exclude mode.
    public var resolvedVpnDnsDomains: [String] {
        resolvedSplitMode == .include ? resolvedDomains : []
    }

    /// A host that only answers through the tunnel, to check it after wake or a network change:
    /// `keepAlive.host`, else the first entry of `hosts`. Route addresses aren't used: a subnet's
    /// network address rarely answers pings, and a false alarm would end a working session.
    public var tunnelCheckHost: String? {
        if let host = keepAlive?.host, !host.isEmpty { return host }
        return hosts.first
    }
    /// `~` expanded: openconnect runs as root, where `~` would mean root's home.
    public var resolvedCertificate: String? { certificate.map(expandingTilde) }
    public var resolvedCertificateKey: String? { certificateKey.map(expandingTilde) }

    /// Without a HIP report many GlobalProtect gateways drop the session at the first HIP check,
    /// so `gp` profiles use openconnect's bundled hipreport.sh unless told otherwise.
    public var resolvedHipReport: String? {
        if let hipReport { return hipReport.isEmpty ? nil : hipReport }
        guard resolvedProtocol == "gp" else { return nil }
        return FileManager.default.isExecutableFile(atPath: defaultBundledHipReportPath)
            ? defaultBundledHipReportPath : nil
    }

    /// The host to ping and the interval in minutes, or nil when keepalive is off or has no host.
    /// Without an explicit host, the first VPN host or the address of the first route is used.
    public var resolvedKeepAlive: (host: String, intervalMinutes: Int)? {
        guard let keepAlive else { return nil }
        let host = keepAlive.host
            ?? hosts.first
            ?? routes.first.map { String($0.split(separator: "/", maxSplits: 1)[0]) }
        guard let host, !host.isEmpty else { return nil }
        return (host, keepAlive.intervalMinutes ?? 5)
    }
}

/// Expands a leading `~` or `~/` to the current user's home directory.
public func expandingTilde(_ path: String) -> String {
    (path as NSString).expandingTildeInPath
}

public func profileURL(named name: String) throws -> URL {
    // Profile names map directly to file names, so keep them to a single path component.
    guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), !name.hasPrefix("-") else {
        throw LapinError("Invalid profile name '\(name)'.")
    }
    guard !commandNames.contains(name) else {
        throw LapinError("'\(name)' is a command name and can't be used as a profile.")
    }
    return configDirectory.appendingPathComponent("\(name).json")
}

/// Raw URL of the profile JSON Schema, written into new profiles as `$schema`.
public let profileSchemaURL = "https://raw.githubusercontent.com/kaskenov/lapin-vpn/main/schema/profile.schema.json"

public func loadProfile(named name: String) throws -> Profile {
    try loadProfileWithWarnings(named: name).profile
}

/// Loads and validates the profile, and also returns warnings that don't stop it from working,
/// such as unknown keys (usually typos like `keepalive`).
public func loadProfileWithWarnings(named name: String) throws -> (profile: Profile, warnings: [String]) {
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found. Create it with 'lapin create \(name)'.")
    }
    return try validateProfile(Data(contentsOf: url), file: url)
}

/// Decodes and checks profile JSON; `file` names it in messages. Returns warnings that don't stop it
/// from working, such as unknown keys (usually typos like `keepalive`).
public func validateProfile(_ data: Data, file url: URL) throws -> (profile: Profile, warnings: [String]) {
    let profile: Profile
    do {
        profile = try JSONDecoder().decode(Profile.self, from: data)
    } catch let error as DecodingError {
        throw LapinError("Invalid config \(url.path): \(describe(error))")
    }
    if let command = profile.passwordCommand {
        guard !command.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw LapinError("Invalid config \(url.path): passwordCommand is empty.")
        }
    } else {
        for (key, value) in [("keychainService", profile.keychainService), ("keychainAccount", profile.keychainAccount)] where value == nil {
            throw LapinError("Invalid config \(url.path): missing key '\(key)' (needed unless passwordCommand is set).")
        }
    }
    if let route = profile.routes.first(where: { Network($0) == nil }) {
        throw LapinError("Invalid config \(url.path): route '\(route)' is not a subnet like 10.20.0.0/16 (put hostnames in 'hosts').")
    }
    if let domain = profile.domains?.first(where: { normalizedDomain($0) == nil }) {
        throw LapinError("Invalid config \(url.path): domain '\(domain)' is not a domain name like company.com (no wildcards, no URLs).")
    }
    if Set(profile.resolvedDomains).count != profile.resolvedDomains.count {
        throw LapinError("Invalid config \(url.path): domains lists the same domain twice.")
    }
    if let mode = profile.splitMode, Profile.SplitMode(rawValue: mode) == nil {
        throw LapinError("Invalid config \(url.path): splitMode must be \"include\" or \"exclude\" (got \"\(mode)\").")
    }
    if let route = profile.excludeRoutes?.first(where: { Network($0) == nil }) {
        throw LapinError("Invalid config \(url.path): excludeRoutes entry '\(route)' is not a subnet like 10.20.0.0/16 (put hostnames in 'excludeHosts').")
    }
    if let domain = profile.excludeDomains?.first(where: { normalizedDomain($0) == nil }) {
        throw LapinError("Invalid config \(url.path): excludeDomains entry '\(domain)' is not a domain name like company.com.")
    }
    if Set(profile.resolvedExcludeDomains).count != profile.resolvedExcludeDomains.count {
        throw LapinError("Invalid config \(url.path): excludeDomains lists the same domain twice.")
    }
    if profile.resolvedSystemDnsForGateway, Network(profile.gateway) != nil || normalizedDomain(profile.gateway) == nil {
        throw LapinError("Invalid config \(url.path): systemDnsForGateway needs a hostname gateway, not an IP address.")
    }
    if let keepAlive = profile.keepAlive {
        if let interval = keepAlive.intervalMinutes, interval < 1 {
            throw LapinError("Invalid config \(url.path): keepAlive.intervalMinutes must be at least 1.")
        }
        if profile.resolvedKeepAlive == nil {
            throw LapinError("Invalid config \(url.path): keepAlive needs a 'host' when the profile has no hosts or routes.")
        }
    }
    if let mfa = profile.mfa, mfa != "prompt" {
        throw LapinError("Invalid config \(url.path): mfa must be \"prompt\" (got \"\(mfa)\").")
    }
    if profile.certificateKey != nil, profile.certificate == nil {
        throw LapinError("Invalid config \(url.path): certificateKey needs certificate.")
    }
    for (key, path) in [("certificate", profile.resolvedCertificate), ("certificateKey", profile.resolvedCertificateKey)] {
        guard let path else { continue }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
              FileManager.default.isReadableFile(atPath: path) else {
            throw LapinError("Invalid config \(url.path): \(key) '\(path)' is not a readable file.")
        }
    }
    var warnings = unknownProfileKeys(in: data).map { "unknown key '\($0)' in \(url.lastPathComponent)" }
    switch profile.resolvedSplitMode {
    case .include:
        let gatewayUnderDomains = domain(containing: profile.gateway, in: profile.resolvedDomains)
        if let matched = gatewayUnderDomains, !profile.resolvedSystemDnsForGateway {
            warnings.append("the gateway \(profile.gateway) is under domain \(matched), so while connected it's looked up through the VPN's DNS too; set systemDnsForGateway to true to keep the Mac's DNS")
        }
        if profile.resolvedSystemDnsForGateway, gatewayUnderDomains == nil {
            warnings.append("systemDnsForGateway is set, but the gateway \(profile.gateway) is not under domains, so it already uses the Mac's DNS")
        }
        if !(profile.excludeRoutes ?? []).isEmpty || !(profile.excludeHosts ?? []).isEmpty || !(profile.excludeDomains ?? []).isEmpty {
            warnings.append("excludeRoutes/excludeHosts/excludeDomains are ignored while splitMode is include")
        }
    case .exclude:
        if !profile.routes.isEmpty || !profile.hosts.isEmpty || !(profile.domains ?? []).isEmpty {
            warnings.append("routes/hosts/domains are ignored while splitMode is exclude")
        }
        if profile.resolvedSystemDnsForGateway,
           domain(containing: profile.gateway, in: profile.resolvedExcludeDomains) != nil {
            warnings.append("systemDnsForGateway is redundant: the gateway is already under excludeDomains")
        }
        if profile.resolvedExcludeHosts.isEmpty, profile.resolvedExcludeDomains.isEmpty,
           profile.resolvedExcludeRoutes.isEmpty {
            warnings.append("exclude mode with empty exclude lists sends all traffic through the VPN")
        }
    }
    return (profile, warnings)
}

/// Keys in the profile JSON that lapin doesn't read, as dotted paths (`keepAlive.interval`).
/// `$schema` is allowed so editors can find the schema.
public func unknownProfileKeys(in data: Data) -> [String] {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
    let known = Set(Profile.CodingKeys.allCases.map(\.rawValue)).union(["$schema"])
    var unknown = object.keys.filter { !known.contains($0) }.sorted()
    if let keepAlive = object[Profile.CodingKeys.keepAlive.rawValue] as? [String: Any] {
        let knownKeepAlive = Set(Profile.KeepAlive.CodingKeys.allCases.map(\.rawValue))
        unknown += keepAlive.keys.filter { !knownKeepAlive.contains($0) }.sorted().map { "keepAlive.\($0)" }
    }
    return unknown
}

public func describe(_ error: DecodingError) -> String {
    switch error {
    case .keyNotFound(let key, _):
        return "missing key '\(key.stringValue)'"
    case .typeMismatch(_, let context), .valueNotFound(_, let context):
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return "wrong type for '\(path)'"
    case .dataCorrupted(let context):
        return context.debugDescription
    @unknown default:
        return "\(error)"
    }
}

public func profileTemplate(named name: String) -> String {
    """
    {
      "$schema": "\(profileSchemaURL)",
      "gateway": "vpn.example.com",
      "username": "your.name",
      "keychainService": "\(defaultKeychainService(named: name))",
      "keychainAccount": "your.name",
      "routes": ["10.0.0.0/8"],
      "hosts": ["intranet.example.com"]
    }

    """
}

/// Names of all `*.json` profiles in the config directory, sorted.
public func profileNames() -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: configDirectory.path)) ?? []
    return files
        .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
        .map { String($0.dropLast(".json".count)) }
        .sorted()
}