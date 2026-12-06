import Foundation

// JSON documents for `list`, `show`, and `doctor` with `--json`. Like `StatusReport`, each has
// `schemaVersion`; unknown values are null rather than missing, so readers can rely on every key.

/// Where a profile's VPN password comes from: `keychain` (saved), `command` (passwordCommand), or
/// `none` (lapin asks when connecting).
public enum PasswordSource: String, Encodable {
    case keychain, command, none

    public static func of(_ profile: Profile) -> PasswordSource {
        if profile.passwordCommand != nil { return .command }
        return hasPassword(for: profile) ? .keychain : .none
    }
}

public struct ProfileListReport: Encodable {
    public let schemaVersion = 1
    public let profiles: [ProfileListEntry]

    public init(profiles: [ProfileListEntry]) { self.profiles = profiles }

    private enum CodingKeys: String, CodingKey { case schemaVersion, profiles }
}

public struct ProfileListEntry: Encodable {
    public let name: String
    public var gateway: String?
    public var username: String?
    public var password: PasswordSource?
    public let connected: Bool
    /// Connected with `lapin up -d`.
    public var background = false
    /// Set when the profile couldn't be loaded; gateway, username, and password are null then.
    public var error: String?

    public init(name: String, connected: Bool) {
        self.name = name
        self.connected = connected
    }

    private enum CodingKeys: String, CodingKey { case name, gateway, username, password, connected, background, error }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(gateway, forKey: .gateway)
        try container.encode(username, forKey: .username)
        try container.encode(password, forKey: .password)
        try container.encode(connected, forKey: .connected)
        try container.encode(background, forKey: .background)
        try container.encode(error, forKey: .error)
    }
}

public func profileListEntry(named name: String) -> ProfileListEntry {
    var entry = ProfileListEntry(name: name, connected: isConnected(named: name))
    entry.background = entry.connected && readSessionState(named: name)?.background == true
    do {
        let profile = try loadProfile(named: name)
        entry.gateway = profile.gateway
        entry.username = profile.username
        entry.password = PasswordSource.of(profile)
    } catch {
        entry.error = "\(error)"
    }
    return entry
}

public struct ShowReport: Encodable {
    public let schemaVersion = 1
    public let name: String
    public let profile: ResolvedProfile

    public init(name: String, profile: ResolvedProfile) {
        self.name = name
        self.profile = profile
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, name, profile }
}

extension DoctorLine: Encodable {
    private enum CodingKeys: String, CodingKey { case status, message }

    /// `ok`, `warn`, or `fail`.
    public var status: String {
        switch self {
        case .ok: return "ok"
        case .warn: return "warn"
        case .fail: return "fail"
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(status, forKey: .status)
        try container.encode(message, forKey: .message)
    }
}

/// One titled group of doctor checks, such as "Sudo".
public struct DoctorSection: Encodable {
    public let title: String
    public var checks: [DoctorLine]

    public init(title: String, checks: [DoctorLine] = []) {
        self.title = title
        self.checks = checks
    }
}

extension DoctorProfileReport: Encodable {
    private enum CodingKeys: String, CodingKey { case name, gateway, valid, password, connected, background, findings }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(configOK ? gateway : nil, forKey: .gateway)
        try container.encode(configOK, forKey: .valid)
        let password: PasswordSource? = !configOK ? nil
            : passwordFromCommand ? .command
            : passwordSaved ? .keychain : PasswordSource.none
        try container.encode(password, forKey: .password)
        try container.encode(connected, forKey: .connected)
        try container.encode(background, forKey: .background)
        try container.encode(findings, forKey: .findings)
    }
}

public struct DoctorReport: Encodable {
    public let schemaVersion = 1
    public let sections: [DoctorSection]
    public let profiles: [DoctorProfileReport]

    public init(sections: [DoctorSection], profiles: [DoctorProfileReport]) {
        self.sections = sections
        self.profiles = profiles
    }

    private var allChecks: [DoctorLine] { sections.flatMap(\.checks) + profiles.flatMap(\.findings) }
    public var failures: Int { allChecks.filter(\.isFailure).count }
    public var warnings: Int {
        allChecks.filter { if case .warn = $0 { return true } else { return false } }.count
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, ok, failures, warnings, sections, profiles }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(failures == 0, forKey: .ok)
        try container.encode(failures, forKey: .failures)
        try container.encode(warnings, forKey: .warnings)
        try container.encode(sections, forKey: .sections)
        try container.encode(profiles, forKey: .profiles)
    }
}
