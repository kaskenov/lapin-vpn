import Foundation

enum DoctorLine {
    case ok(String)
    case warn(String)
    case fail(String)

    var isFailure: Bool {
        if case .fail = self { return true }
        return false
    }

    func emit() {
        switch self {
        case .ok(let message): Swift.print("  ok     \(message)")
        case .warn(let message): Swift.print("  warn   \(message)")
        case .fail(let message): Swift.print("  fail   \(message)")
        }
    }
}

func doctorCheckExecutable(at path: String, name: String) -> DoctorLine {
    if FileManager.default.isExecutableFile(atPath: path) {
        return .ok("\(name): \(path)")
    }
    if FileManager.default.fileExists(atPath: path) {
        return .fail("\(name): not executable at \(path)")
    }
    return .fail("\(name): not found at \(path) (try: brew install openconnect vpn-slice)")
}

struct DoctorProfileReport {
    let name: String
    let gateway: String
    let configOK: Bool
    let passwordSaved: Bool
    let connected: Bool
    let notes: [String]
    let findings: [DoctorLine]
}

func doctorProfileReport(named name: String) -> DoctorProfileReport {
    var findings: [DoctorLine] = []
    var notes: [String] = []

    func note(_ line: DoctorLine) {
        findings.append(line)
        let text: String
        switch line {
        case .ok(let message): text = message
        case .warn(let message): text = message
        case .fail(let message): text = message
        }
        notes.append(text)
    }

    do {
        let profile = try loadProfile(named: name)
        let gateway = "\(profile.username)@\(profile.host)"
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
        let passwordSaved = hasPassword(for: profile)
        if !passwordSaved {
            note(.fail("no keychain password; run 'lapin password \(name)'"))
        }
        let connected = isConnected(named: name)
        if connected {
            note(.warn("connected in another terminal"))
        }
        return DoctorProfileReport(
            name: name,
            gateway: gateway,
            configOK: true,
            passwordSaved: passwordSaved,
            connected: connected,
            notes: notes,
            findings: findings
        )
    } catch {
        note(.fail("\(error)"))
        return DoctorProfileReport(
            name: name,
            gateway: "—",
            configOK: false,
            passwordSaved: false,
            connected: isConnected(named: name),
            notes: notes,
            findings: findings
        )
    }
}

func printDoctorProfileTable(_ reports: [DoctorProfileReport]) {
    let headers = ["Profile", "Gateway", "Config", "Password", "Status", "Notes"]
    var rows: [[String]] = reports.map { report in
        let password = report.configOK && report.passwordSaved ? "yes" : (report.configOK ? "no" : "—")
        let status = report.connected ? "connected" : "—"
        let notes = report.notes.isEmpty ? "—" : report.notes.joined(separator: "; ")
        return [
            report.name,
            report.gateway,
            report.configOK ? "ok" : "invalid",
            password,
            status,
            notes,
        ]
    }
    rows.insert(headers, at: 0)
    let columnCount = headers.count
    var widths = [Int](repeating: 0, count: columnCount)
    for column in 0..<columnCount {
        widths[column] = rows.map { $0[column].count }.max() ?? 0
    }
    for row in rows {
        let padded = (0..<columnCount).map { column -> String in
            let cell = row[column]
            if column == columnCount - 1 { return cell }
            return cell.padding(toLength: widths[column], withPad: " ", startingAt: 0)
        }
        print("  " + padded.joined(separator: "  "))
    }
}

/// Whether sudo is set up to allow Touch ID (or Apple Watch); macOS 14+ stores this in `sudo_local`.
func sudoUsesTouchID() -> Bool? {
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

func pamLineEnablesTouchID(_ line: Substring) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return !trimmed.hasPrefix("#")
        && trimmed.hasPrefix("auth")
        && trimmed.contains("pam_tid")
}

/// True when `sudo_local` references a `.so` path that is not on disk (breaks all of `sudo`).
func brokenSudoPamModuleLine() -> String? {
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

func doctorWarnOverlapsAmongProfiles() -> [DoctorLine] {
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
            if profileA.host.caseInsensitiveCompare(profileB.host) == .orderedSame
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
        }
    }
    return findings
}

func runDoctor() -> Int32 {
    var failures = 0
    var warnings = 0

    func record(_ line: DoctorLine) {
        line.emit()
        if line.isFailure { failures += 1 }
        if case .warn = line { warnings += 1 }
    }

    print("VPN tools (default Homebrew paths)")
    record(doctorCheckExecutable(at: defaultOpenconnectPath, name: "openconnect"))
    record(doctorCheckExecutable(at: defaultVpnSlicePath, name: "vpn-slice"))
    record(doctorCheckExecutable(at: defaultBundledHipReportPath, name: "hipreport.sh (GlobalProtect)"))

    print("\nSudo")
    if let pid = try? spawn("/usr/bin/sudo", ["-n", "-v"], quiet: true) {
        let status = waitForExit(pid)
        if status == 0 {
            record(.ok("cached credentials (sudo -n -v); connect and reconnect won't stop for your Mac password"))
        } else {
            record(.warn("no cached sudo credentials; run 'sudo -v' before connecting if you want fewer prompts"))
        }
    } else {
        record(.fail("could not run sudo"))
    }
    if let missing = brokenSudoPamModuleLine() {
        record(.fail("sudo_local references missing module \(missing) (sudo is broken until you install it or remove the line)"))
    }
    switch sudoUsesTouchID() {
    case .some(true):
        var touchIdDetail = " via sudo_local"
        if let sudoLocal = try? String(contentsOf: URL(fileURLWithPath: "/etc/pam.d/sudo_local"), encoding: .utf8),
           sudoLocal.contains("pam_reattach") {
            touchIdDetail += " (includes pam_reattach for IDE/tmux)"
        }
        record(.ok("Touch ID (or Apple Watch) is enabled for sudo\(touchIdDetail)"))
    case .some(false):
        record(.warn("Touch ID for sudo is off; uncomment pam_tid.so in /etc/pam.d/sudo_local if you want it"))
    case .none:
        record(.warn("could not read /etc/pam.d/sudo_local"))
    }

    print("\nConfig directory")
    if FileManager.default.fileExists(atPath: configDirectory.path) {
        record(.ok(configDirectory.path))
    } else {
        record(.warn("\(configDirectory.path) does not exist yet; 'lapin create' will create it"))
    }

    let names = profileNames()
    print("\nProfiles")
    if names.isEmpty {
        record(.warn("no profiles; run 'lapin create <name>'"))
    } else {
        let reports = names.map(doctorProfileReport(named:))
        printDoctorProfileTable(reports)
        for report in reports {
            for finding in report.findings {
                if finding.isFailure { failures += 1 }
                if case .warn = finding { warnings += 1 }
            }
        }
    }

    let overlapFindings = doctorWarnOverlapsAmongProfiles()
    if !overlapFindings.isEmpty {
        print("\nOverlaps between profiles")
        for finding in overlapFindings { record(finding) }
    }

    print("")
    if failures > 0 {
        print("Found \(failures) problem\(failures == 1 ? "" : "s")\(warnings > 0 ? " and \(warnings) warning\(warnings == 1 ? "" : "s")" : "").")
        return 1
    }
    if warnings > 0 {
        print("\(warnings) warning\(warnings == 1 ? "" : "s"); ready to connect.")
    } else {
        print("All checks passed.")
    }
    return 0
}