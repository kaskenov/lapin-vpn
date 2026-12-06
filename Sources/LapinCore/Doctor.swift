import Foundation

public enum DoctorLine {
    case ok(String)
    case warn(String)
    case fail(String)

    public var isFailure: Bool {
        if case .fail = self { return true }
        return false
    }

    public var message: String {
        switch self {
        case .ok(let message), .warn(let message), .fail(let message): return message
        }
    }
}

public func doctorCheckExecutable(at path: String, name: String) -> DoctorLine {
    if FileManager.default.isExecutableFile(atPath: path) {
        return .ok("\(name): \(path)")
    }
    if FileManager.default.fileExists(atPath: path) {
        return .fail("\(name): not executable at \(path)")
    }
    return .fail("\(name): not found at \(path) (try: brew install openconnect vpn-slice)")
}

public struct DoctorProfileReport {
    public let name: String
    public let gateway: String
    public let configOK: Bool
    public let passwordSaved: Bool
    public let passwordFromCommand: Bool
    public let connected: Bool
    /// True when connected via `lapin up -d`.
    public let background: Bool
    public let notes: [String]
    public let findings: [DoctorLine]

    public init(
        name: String, gateway: String, configOK: Bool, passwordSaved: Bool,
        passwordFromCommand: Bool, connected: Bool, background: Bool = false,
        notes: [String], findings: [DoctorLine]
    ) {
        self.name = name
        self.gateway = gateway
        self.configOK = configOK
        self.passwordSaved = passwordSaved
        self.passwordFromCommand = passwordFromCommand
        self.connected = connected
        self.background = background
        self.notes = notes
        self.findings = findings
    }

    /// Session column for the Profiles table — not a warn/fail finding.
    public var statusLabel: String {
        guard connected else { return "—" }
        return background ? "connected (background)" : "connected"
    }
}

public func doctorProfileReport(named name: String) -> DoctorProfileReport {
    var findings: [DoctorLine] = []
    var notes: [String] = []

    func note(_ line: DoctorLine) {
        findings.append(line)
        notes.append(line.message)
    }

    do {
        let (profile, warnings) = try loadProfileWithWarnings(named: name)
        let gateway = "\(profile.username)@\(profile.gateway)"
        for warning in warnings { note(.warn(warning)) }
        if profile.resolvedOpenconnectPath != defaultOpenconnectPath {
            let line = doctorCheckExecutable(at: profile.resolvedOpenconnectPath, name: "openconnect")
            if line.isFailure { note(line) }
        }
        if profile.resolvedVpnSlicePath != defaultVpnSlicePath {
            let line = doctorCheckExecutable(at: profile.resolvedVpnSlicePath, name: "vpn-slice")
            if line.isFailure { note(line) }
        }
        if let hip = profile.resolvedHipReport, hip != defaultBundledHipReportPath {
            let line = doctorCheckExecutable(at: hip, name: "hipreport")
            if line.isFailure { note(line) }
        } else if profile.resolvedProtocol == "gp", profile.hipReport == nil,
                  !FileManager.default.isExecutableFile(atPath: defaultBundledHipReportPath) {
            note(.warn("no HIP report script; many GlobalProtect gateways will drop the session"))
        }
        // The key is in `certificateKey`, or inside `certificate` when there's no separate key file.
        if let keyFile = profile.resolvedCertificateKey ?? profile.resolvedCertificate,
           let mode = (try? FileManager.default.attributesOfItem(atPath: keyFile))?[.posixPermissions] as? Int,
           mode & 0o077 != 0 {
            note(.warn("private key \(keyFile) is readable by other users; run 'chmod 600 \(keyFile)'"))
        }
        for domain in profile.resolvedVpnDnsDomains + profile.resolvedMacDnsDomains where resolverFileState(for: domain) == .foreign {
            note(.warn("\(resolverDirectory)/\(domain) belongs to another program; lapin leaves it, so \(domain) won't use lapin's DNS settings"))
        }
        if profile.resolvedSplitMode == .include,
           !profile.resolvedVpnDnsDomains.isEmpty,
           profile.routes.isEmpty, profile.hosts.isEmpty {
            note(.warn("domains set but routes and hosts are empty; names resolve via VPN DNS but traffic may not use the tunnel"))
        }
        // passwordCommand isn't run here: it may prompt, unlock a vault, or be slow.
        let passwordFromCommand = profile.passwordCommand != nil
        let passwordSaved = !passwordFromCommand && hasPassword(for: profile)
        if !passwordFromCommand, !passwordSaved {
            note(.warn("no keychain password; 'lapin \(name)' will ask for it, or run 'lapin password \(name)'"))
        }
        let connected = isConnected(named: name)
        let background = connected && (readSessionState(named: name)?.background == true)
        return DoctorProfileReport(
            name: name,
            gateway: gateway,
            configOK: true,
            passwordSaved: passwordSaved,
            passwordFromCommand: passwordFromCommand,
            connected: connected,
            background: background,
            notes: notes,
            findings: findings
        )
    } catch {
        note(.fail("\(error)"))
        let connected = isConnected(named: name)
        return DoctorProfileReport(
            name: name,
            gateway: "—",
            configOK: false,
            passwordSaved: false,
            passwordFromCommand: false,
            connected: connected,
            background: connected && (readSessionState(named: name)?.background == true),
            notes: notes,
            findings: findings
        )
    }
}

/// Whether sudo is set up to allow Touch ID (or Apple Watch); macOS 14+ stores this in `sudo_local`.
public func sudoUsesTouchID() -> Bool? {
    var pamConfigs = ["/etc/pam.d/sudo_local", "/etc/pam.d/sudo"]
    if let sudo = try? String(contentsOf: URL(fileURLWithPath: "/etc/pam.d/sudo"), encoding: .utf8),
       sudo.split(separator: "\n").contains(where: { $0.contains("include") && $0.contains("sudo_local") }) {
        pamConfigs = ["/etc/pam.d/sudo_local"]
    }
    for path in pamConfigs {
        guard let text = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else { continue }
        if text.split(separator: "\n").contains(where: pamLineEnablesTouchID) { return true }
    }
    if pamConfigs == ["/etc/pam.d/sudo_local"], FileManager.default.fileExists(atPath: "/etc/pam.d/sudo_local") {
        return false
    }
    return nil
}

public func pamLineEnablesTouchID(_ line: Substring) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return !trimmed.hasPrefix("#")
        && trimmed.hasPrefix("auth")
        && trimmed.contains("pam_tid")
}

/// True when `sudo_local` references a `.so` path that is not on disk (breaks all of `sudo`).
public func brokenSudoPamModuleLine() -> String? {
    guard let text = try? String(contentsOf: URL(fileURLWithPath: "/etc/pam.d/sudo_local"), encoding: .utf8) else {
        return nil
    }
    for line in text.split(separator: "\n") {
        let trimmed = String(line.trimmingCharacters(in: .whitespaces))
        guard !trimmed.hasPrefix("#"), trimmed.hasPrefix("auth") else { continue }
        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        guard let last = parts.last else { continue }
        let path = String(last)
        guard path.contains("/") else { continue }
        if !FileManager.default.fileExists(atPath: path) { return path }
    }
    return nil
}

public func doctorWarnOverlapsAmongProfiles() -> [DoctorLine] {
    var loaded: [(String, Profile)] = []
    for name in profileNames() {
        if let profile = try? loadProfile(named: name) {
            loaded.append((name, profile))
        }
    }
    var findings: [DoctorLine] = []
    for index in loaded.indices {
        let (nameA, profileA) = loaded[index]
        for other in loaded[(index + 1)...] {
            let (nameB, profileB) = other
            if profileA.gateway.caseInsensitiveCompare(profileB.gateway) == .orderedSame
                && profileA.username == profileB.username {
                findings.append(.warn(
                    "'\(nameA)' and '\(nameB)' use the same gateway and username; only one session may stay up."
                ))
            }
            for route in profileA.routes {
                guard let network = Network(route) else { continue }
                for otherRoute in profileB.routes where Network(otherRoute).map(network.overlaps) == true {
                    findings.append(.warn(
                        "route \(route) (\(nameA)) overlaps \(otherRoute) (\(nameB)); traffic in the overlap follows whichever VPN connected last."
                    ))
                }
            }
            let sharedHosts = Set(profileA.hosts.map { $0.lowercased() })
                .intersection(profileB.hosts.map { $0.lowercased() })
            for host in sharedHosts.sorted() {
                findings.append(.warn(
                    "host \(host) appears in both '\(nameA)' and '\(nameB)'; only one /etc/hosts entry can win."
                ))
            }
            for domain in sharedDomains(profileA.resolvedVpnDnsDomains, profileB.resolvedVpnDnsDomains) {
                findings.append(.warn(
                    "domain \(domain) appears in both '\(nameA)' and '\(nameB)'; it resolves through whichever connected first."
                ))
            }
            if profileA.resolvedSplitMode == .exclude || profileB.resolvedSplitMode == .exclude {
                findings.append(.warn(
                    "'\(nameA)' and '\(nameB)': exclude mode installs a default route; don't run it beside another connected profile."
                ))
            }
        }
    }
    return findings
}
