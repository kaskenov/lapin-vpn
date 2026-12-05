import Foundation

/// A VPN profile loaded from `~/.config/lapin/<profile>.json`.
public struct Profile: Decodable {
    public let host: String
    public let username: String
    public let keychainAccount: String
    public let keychainService: String
    /// Subnets (CIDR) routed through the VPN.
    public let routes: [String]
    /// Exact hostnames resolved via the VPN's DNS at connect time, added to /etc/hosts and routed.
    public let hosts: [String]

    // Optional overrides; defaults are applied when omitted.
    public let `protocol`: String?
    public let openconnectPath: String?
    public let vpnSlicePath: String?
    /// Script that answers GlobalProtect HIP checks; "" turns it off.
    public let hipReport: String?
    /// Log in again when openconnect gives up on the session (e.g. "Cookie was rejected").
    public let reconnect: Bool?
    /// Passed to openconnect as-is, before the host.
    public let openconnectArguments: [String]?
    /// Periodic ping through the tunnel so the gateway's idle timeout doesn't end the session.
    public let keepAlive: KeepAlive?

    public struct KeepAlive: Decodable {
        public let host: String?
        public let intervalMinutes: Int?
    }

    public var resolvedProtocol: String { `protocol` ?? "gp" }
    public var resolvedOpenconnectPath: String { openconnectPath ?? defaultOpenconnectPath }
    public var resolvedVpnSlicePath: String { vpnSlicePath ?? defaultVpnSlicePath }
    public var resolvedReconnect: Bool { reconnect ?? true }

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

public func loadProfile(named name: String) throws -> Profile {
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found. Create it with 'lapin create \(name)'.")
    }
    let profile: Profile
    do {
        let data = try Data(contentsOf: url)
        profile = try JSONDecoder().decode(Profile.self, from: data)
    } catch let error as DecodingError {
        throw LapinError("Invalid config \(url.path): \(describe(error))")
    }
    if let route = profile.routes.first(where: { Network($0) == nil }) {
        throw LapinError("Invalid config \(url.path): route '\(route)' is not a subnet like 10.20.0.0/16 (put hostnames in 'hosts').")
    }
    if let keepAlive = profile.keepAlive {
        if let interval = keepAlive.intervalMinutes, interval < 1 {
            throw LapinError("Invalid config \(url.path): keepAlive.intervalMinutes must be at least 1.")
        }
        if profile.resolvedKeepAlive == nil {
            throw LapinError("Invalid config \(url.path): keepAlive needs a 'host' when the profile has no hosts or routes.")
        }
    }
    return profile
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
      "host": "vpn.example.com",
      "username": "your.name",
      "keychainService": "lapin.\(name)",
      "keychainAccount": "your.name",
      "routes": ["10.0.0.0/8"],
      "hosts": ["intranet.example.com"]
    }

    """
}

/// Parses the profile argument of a command: a positional `<name>`, or the undocumented
/// `--config=<name>` / `--config <name>` / `-c <name>` for scripts. Returns nil if none was given.
public func profileArgument(from arguments: [String]) throws -> String? {
    var name: String?
    func setName(_ value: String) throws {
        guard name == nil else { throw LapinError("Only one profile can be given. See 'lapin help'.") }
        name = value
    }

    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument.hasPrefix("--config=") {
            try setName(String(argument.dropFirst("--config=".count)))
        } else if argument == "--config" || argument == "-c" {
            index += 1
            guard index < arguments.count else { throw LapinError("\(argument) requires a profile name.") }
            try setName(arguments[index])
        } else if argument.hasPrefix("-") {
            throw LapinError("Unknown option '\(argument)'. See 'lapin help'.")
        } else {
            try setName(argument)
        }
        index += 1
    }
    return name
}

/// Names of all `*.json` profiles in the config directory, sorted.
public func profileNames() -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: configDirectory.path)) ?? []
    return files
        .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
        .map { String($0.dropLast(".json".count)) }
        .sorted()
}