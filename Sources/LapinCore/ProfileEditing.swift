import Foundation

/// The JSON type of a profile key, for `lapin set`.
public enum ProfileValueKind: Equatable {
    case string, bool, integer, strings
}

/// The kind of a top-level key; nil for `keepAlive`, which is set through `keepAlive.<key>`.
public func valueKind(of key: Profile.CodingKeys) -> ProfileValueKind? {
    switch key {
    case .gateway, .username, .keychainAccount, .keychainService, .protocol, .openconnectPath, .vpnSlicePath,
         .hipReport, .passwordCommand, .onConnect, .onDisconnect, .certificate, .certificateKey, .mfa, .splitMode:
        return .string
    case .reconnect, .notifications, .reconnectOnNetworkChange, .systemDnsForGateway:
        return .bool
    case .routes, .hosts, .domains, .excludeRoutes, .excludeHosts, .excludeDomains, .openconnectArguments:
        return .strings
    case .keepAlive:
        return nil
    }
}

public func valueKind(of key: Profile.KeepAlive.CodingKeys) -> ProfileValueKind {
    switch key {
    case .host: return .string
    case .intervalMinutes: return .integer
    }
}

/// A key path `lapin set` accepts: a top-level key, or `keepAlive.host` / `keepAlive.intervalMinutes`.
struct ProfileKeyPath {
    let path: [String]
    let kind: ProfileValueKind

    init(_ text: String) throws {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 1, let key = Profile.CodingKeys(rawValue: parts[0]) {
            guard let keyKind = valueKind(of: key) else {
                throw LapinError("Set keepAlive through 'keepAlive.host' and 'keepAlive.intervalMinutes'.", kind: .usage)
            }
            path = parts
            kind = keyKind
        } else if parts.count == 2, parts[0] == Profile.CodingKeys.keepAlive.rawValue,
                  let key = Profile.KeepAlive.CodingKeys(rawValue: parts[1]) {
            path = parts
            kind = valueKind(of: key)
        } else {
            throw LapinError("Unknown profile key '\(text)'. Keys are listed in schema/profile.schema.json.", kind: .usage)
        }
    }

    /// The JSON value for the command-line values.
    func value(from values: [String]) throws -> Any {
        let name = path.joined(separator: ".")
        func single() throws -> String {
            guard values.count == 1, let value = values.first else {
                throw LapinError("'\(name)' takes exactly one value.", kind: .usage)
            }
            return value
        }
        switch kind {
        case .strings:
            return values
        case .string:
            return try single()
        case .bool:
            let value = try single()
            switch value.lowercased() {
            case "true", "yes", "on": return true
            case "false", "no", "off": return false
            default: throw LapinError("'\(name)' is true or false, not '\(value)'.", kind: .usage)
            }
        case .integer:
            let value = try single()
            guard let number = Int(value) else {
                throw LapinError("'\(name)' is a whole number, not '\(value)'.", kind: .usage)
            }
            return number
        }
    }
}

private func profileObject(_ data: Data) throws -> [String: Any] {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw LapinError("The profile is not a JSON object.")
    }
    return object
}

/// The profile JSON with `key` set to `values` (several for list keys like `routes`), or removed when
/// `values` is nil. The result isn't validated; `writeProfile` does that.
public func settingProfileKey(_ key: String, to values: [String]?, in data: Data) throws -> Data {
    let keyPath = try ProfileKeyPath(key)
    var object = try profileObject(data)
    let newValue = try values.map(keyPath.value(from:))
    if keyPath.path.count == 1 {
        object[keyPath.path[0]] = newValue
    } else {
        var keepAlive = object[keyPath.path[0]] as? [String: Any] ?? [:]
        keepAlive[keyPath.path[1]] = newValue
        // Removing the last keepAlive key turns keepalive off rather than leaving `{}`, which means "on".
        object[keyPath.path[0]] = keepAlive.isEmpty && newValue == nil ? nil : keepAlive
    }
    return Data((prettyJSON(object: object) + "\n").utf8)
}

/// Validates the JSON and writes it as profile `name`, replacing the file atomically. `creating`
/// refuses an existing profile; otherwise the profile must exist. New profiles get `$schema`.
/// Returns the validation warnings (unknown keys).
@discardableResult
public func writeProfile(named name: String, _ data: Data, creating: Bool) throws -> [String] {
    let url = try profileURL(named: name)
    let exists = FileManager.default.fileExists(atPath: url.path)
    if creating, exists {
        throw LapinError("Profile '\(name)' already exists. Change it with 'lapin edit \(name) --from-json -' or 'lapin set'.")
    }
    if !creating, !exists {
        throw LapinError("Profile '\(name)' not found. Create it with 'lapin create \(name)'.")
    }

    var object = try profileObject(data)
    if creating, object["$schema"] == nil { object["$schema"] = profileSchemaURL }
    let text = Data((prettyJSON(object: object) + "\n").utf8)
    let warnings = try validateProfile(text, file: url).warnings
    try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
    try text.write(to: url, options: .atomic)
    return warnings
}
