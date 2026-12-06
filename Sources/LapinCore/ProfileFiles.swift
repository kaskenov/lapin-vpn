import Foundation

/// The profile with every default filled in: what lapin will actually use when connecting.
/// `hipReport`, `keepAlive`, and other optional keys are `null` when they're off or unset.
/// The password is never part of it.
public struct ResolvedProfile: Encodable {
    public let profile: Profile

    public init(_ profile: Profile) { self.profile = profile }

    private enum Keys: String, CodingKey {
        case gateway, username, keychainService, keychainAccount, routes, hosts, domains
        case splitMode, systemDnsForGateway, excludeRoutes, excludeHosts, excludeDomains
        case `protocol`, openconnectPath, vpnSlicePath, hipReport, reconnect, openconnectArguments, keepAlive
        case certificate, certificateKey, passwordCommand, notifications, onConnect, onDisconnect
        case reconnectOnNetworkChange, mfa
    }

    private struct KeepAlive: Encodable {
        let host: String
        let intervalMinutes: Int
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(profile.gateway, forKey: .gateway)
        try container.encode(profile.username, forKey: .username)
        try container.encode(profile.keychainService, forKey: .keychainService)
        try container.encode(profile.keychainAccount, forKey: .keychainAccount)
        try container.encode(profile.routes, forKey: .routes)
        try container.encode(profile.hosts, forKey: .hosts)
        try container.encode(profile.resolvedDomains, forKey: .domains)
        try container.encode(profile.resolvedSplitMode.rawValue, forKey: .splitMode)
        try container.encode(profile.resolvedSystemDnsForGateway, forKey: .systemDnsForGateway)
        try container.encode(profile.excludeRoutes ?? [], forKey: .excludeRoutes)
        try container.encode(profile.excludeHosts ?? [], forKey: .excludeHosts)
        try container.encode(profile.resolvedExcludeDomains, forKey: .excludeDomains)
        try container.encode(profile.resolvedProtocol, forKey: .protocol)
        try container.encode(profile.resolvedOpenconnectPath, forKey: .openconnectPath)
        try container.encode(profile.resolvedVpnSlicePath, forKey: .vpnSlicePath)
        try container.encode(profile.resolvedHipReport, forKey: .hipReport)
        try container.encode(profile.resolvedReconnect, forKey: .reconnect)
        try container.encode(profile.resolvedReconnectOnNetworkChange, forKey: .reconnectOnNetworkChange)
        try container.encode(profile.mfa, forKey: .mfa)
        try container.encode(profile.openconnectArguments ?? [], forKey: .openconnectArguments)
        try container.encode(profile.passwordCommand, forKey: .passwordCommand)
        try container.encode(profile.resolvedNotifications, forKey: .notifications)
        try container.encode(profile.onConnect, forKey: .onConnect)
        try container.encode(profile.onDisconnect, forKey: .onDisconnect)
        try container.encode(profile.resolvedCertificate, forKey: .certificate)
        try container.encode(profile.resolvedCertificateKey, forKey: .certificateKey)
        try container.encode(profile.resolvedKeepAlive.map { KeepAlive(host: $0.host, intervalMinutes: $0.intervalMinutes) }, forKey: .keepAlive)
    }

    public func json() throws -> String {
        try prettyJSON(self)
    }
}

/// The keychain service a profile named `name` gets from the template, `copy`, and `rename`.
public func defaultKeychainService(named name: String) -> String {
    "lapin.\(name)"
}

/// Returns the profile JSON with `keychainService` set to `service`. The rest of the file is kept
/// as written; only if the key can't be found textually is the JSON re-serialized.
public func settingKeychainService(_ service: String, in text: String) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let quoted = String(decoding: try encoder.encode(service), as: UTF8.self)

    let pattern = #"("keychainService"\s*:\s*)"(?:[^"\\]|\\.)*""#
    let regex = try NSRegularExpression(pattern: pattern)
    let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    if matches.count == 1, let whole = Range(matches[0].range, in: text), let key = Range(matches[0].range(at: 1), in: text) {
        let rewritten = text.replacingCharacters(in: whole, with: text[key] + quoted)
        if keychainService(in: rewritten) == service { return rewritten }
    }

    guard var object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
        throw LapinError("Profile is not a JSON object.")
    }
    object[Profile.CodingKeys.keychainService.rawValue] = service
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self) + "\n"
}

private func keychainService(in text: String) -> String? {
    let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    return object?[Profile.CodingKeys.keychainService.rawValue] as? String
}

public enum PasswordCopyResult {
    case copied
    case noneSaved
    /// The profile reads its password from `passwordCommand`, so there was nothing to copy.
    case usesCommand
}

/// Copies profile `source` to `target` with `keychainService` set to `lapin.<target>`, and copies
/// the saved password to the new keychain item. Reading the old password may show a keychain prompt.
@discardableResult
public func copyProfile(from source: String, to target: String) throws -> PasswordCopyResult {
    let sourceURL = try profileURL(named: source)
    let targetURL = try profileURL(named: target)
    let sourceProfile = try loadProfile(named: source)
    guard !FileManager.default.fileExists(atPath: targetURL.path) else {
        throw LapinError("Profile '\(target)' already exists.")
    }

    let text = try String(contentsOf: sourceURL, encoding: .utf8)
    // A passwordCommand profile without keychain keys is copied as it is.
    let rewritten = sourceProfile.keychainService == nil
        ? text
        : try settingKeychainService(defaultKeychainService(named: target), in: text)
    let targetProfile = try JSONDecoder().decode(Profile.self, from: Data(rewritten.utf8))

    try Data(rewritten.utf8).write(to: targetURL, options: .withoutOverwriting)
    if sourceProfile.passwordCommand != nil { return .usesCommand }
    do {
        guard let password = try readPassword(for: sourceProfile) else { return .noneSaved }
        try storePassword(password, for: targetProfile)
        return .copied
    } catch {
        try? FileManager.default.removeItem(at: targetURL)
        throw error
    }
}

/// Copies the profile, then removes the old file, lock, and keychain item. Refused while connected.
@discardableResult
public func renameProfile(from source: String, to target: String) throws -> PasswordCopyResult {
    let sourceURL = try profileURL(named: source)
    guard FileManager.default.fileExists(atPath: sourceURL.path) else {
        throw LapinError("Profile '\(source)' not found.")
    }
    guard !isConnected(named: source) else {
        throw LapinError("Profile '\(source)' is connected. Disconnect it first: 'lapin down \(source)'.")
    }
    let sourceProfile = try loadProfile(named: source)
    let result = try copyProfile(from: source, to: target)

    let sameItem = sourceProfile.keychainService == defaultKeychainService(named: target)
    if result == .copied, !sameItem {
        try deletePassword(for: sourceProfile)
    }
    try FileManager.default.removeItem(at: sourceURL)
    try? FileManager.default.removeItem(at: lockURL(named: source))
    try? FileManager.default.removeItem(at: stateURL(named: source))
    try? FileManager.default.removeItem(at: eventsURL(named: source))
    return result
}
