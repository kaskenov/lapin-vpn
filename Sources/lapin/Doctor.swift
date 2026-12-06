import Foundation
import LapinCore

extension DoctorLine {
    func emit() {
        switch self {
        case .ok(let message): Swift.print("  ok     \(message)")
        case .warn(let message): Swift.print("  warn   \(message)")
        case .fail(let message): Swift.print("  fail   \(message)")
        }
    }
}

func printDoctorProfileTable(_ reports: [DoctorProfileReport]) {
    let headers = ["Profile", "Gateway", "Config", "Password", "Status", "Notes"]
    var rows: [[String]] = reports.map { report in
        let password = !report.configOK ? "—"
            : report.passwordFromCommand ? "command"
            : report.passwordSaved ? "yes" : "no"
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

private let overlapsTitle = "Overlaps between profiles"

/// Runs every check; the human-readable output and `--json` render the same report.
func doctorReport() -> DoctorReport {
    var sections: [DoctorSection] = []

    var tools = DoctorSection(title: "VPN tools (default Homebrew paths)")
    switch homebrewPrefix.source {
    case .environment: tools.checks.append(.ok("Homebrew prefix: \(homebrewPrefix.path) (from $HOMEBREW_PREFIX)"))
    case .standardLocation: tools.checks.append(.ok("Homebrew prefix: \(homebrewPrefix.path)"))
    case .brewCommand: tools.checks.append(.ok("Homebrew prefix: \(homebrewPrefix.path) (from brew --prefix)"))
    case .fallback: tools.checks.append(.warn("Homebrew not found; assuming \(homebrewPrefix.path) (install from https://brew.sh)"))
    }
    tools.checks.append(doctorCheckExecutable(at: defaultOpenconnectPath, name: "openconnect"))
    tools.checks.append(doctorCheckExecutable(at: defaultVpnSlicePath, name: "vpn-slice"))
    tools.checks.append(doctorCheckExecutable(at: defaultBundledHipReportPath, name: "hipreport.sh (GlobalProtect)"))
    sections.append(tools)

    var sudo = DoctorSection(title: "Sudo")
    if let pid = try? spawn("/usr/bin/sudo", ["-n", "-v"], quiet: true) {
        let status = waitForExit(pid)
        if status == 0 {
            sudo.checks.append(.ok("cached credentials (sudo -n -v); connect and reconnect won't stop for your Mac password"))
        } else {
            sudo.checks.append(.warn("no cached sudo credentials; run 'sudo -v' before connecting if you want fewer prompts"))
        }
    } else {
        sudo.checks.append(.fail("could not run sudo"))
    }
    if let missing = brokenSudoPamModuleLine() {
        sudo.checks.append(.fail("sudo_local references missing module \(missing) (sudo is broken until you install it or remove the line)"))
    }
    switch sudoUsesTouchID() {
    case .some(true):
        var touchIdDetail = " via sudo_local"
        if let sudoLocal = try? String(contentsOf: URL(fileURLWithPath: "/etc/pam.d/sudo_local"), encoding: .utf8),
           sudoLocal.contains("pam_reattach") {
            touchIdDetail += " (includes pam_reattach for IDE/tmux)"
        }
        sudo.checks.append(.ok("Touch ID (or Apple Watch) is enabled for sudo\(touchIdDetail)"))
    case .some(false):
        sudo.checks.append(.warn("Touch ID for sudo is off; uncomment pam_tid.so in /etc/pam.d/sudo_local if you want it"))
    case .none:
        sudo.checks.append(.warn("could not read /etc/pam.d/sudo_local"))
    }
    sections.append(sudo)

    var config = DoctorSection(title: "Config directory")
    if FileManager.default.fileExists(atPath: configDirectory.path) {
        config.checks.append(.ok(configDirectory.path))
    } else {
        config.checks.append(.warn("\(configDirectory.path) does not exist yet; 'lapin create' will create it"))
    }
    sections.append(config)

    var hostsFile = DoctorSection(title: "/etc/hosts")
    let stale = findStaleHostsEntries().stale
    if stale.isEmpty {
        hostsFile.checks.append(.ok("no stale vpn-slice entries"))
    } else {
        let interfaces = Set(stale.map(\.entry.interface)).sorted().joined(separator: ", ")
        hostsFile.checks.append(.warn("\(stale.count) stale vpn-slice entr\(stale.count == 1 ? "y" : "ies") from \(interfaces); run 'lapin cleanup'"))
    }
    sections.append(hostsFile)

    let resolverFiles = lapinResolverFiles()
    let usesDomains = profileNames().contains {
        guard let profile = try? loadProfile(named: $0) else { return false }
        return !profile.resolvedVpnDnsDomains.isEmpty || !profile.resolvedMacDnsDomains.isEmpty
    }
    if usesDomains || !resolverFiles.isEmpty {
        var resolver = DoctorSection(title: resolverDirectory)
        let staleFiles = staleResolverFiles()
        if staleFiles.isEmpty {
            resolver.checks.append(.ok("no stale lapin resolver files"))
        } else {
            let domains = staleFiles.map(\.domain).joined(separator: ", ")
            resolver.checks.append(.warn("resolver files of disconnected profiles: \(domains); run 'lapin cleanup'"))
        }
        sections.append(resolver)
    }

    let names = profileNames()
    if names.isEmpty {
        sections.append(DoctorSection(title: "Profiles", checks: [.warn("no profiles; run 'lapin create <name>'")]))
    }
    let overlaps = doctorWarnOverlapsAmongProfiles()
    if !overlaps.isEmpty {
        sections.append(DoctorSection(title: overlapsTitle, checks: overlaps))
    }
    return DoctorReport(sections: sections, profiles: names.map(doctorProfileReport(named:)))
}

func runDoctor(json: Bool) throws -> Int32 {
    let report = doctorReport()
    if json {
        print(try prettyJSON(report))
        return report.failures > 0 ? ExitCode.failure : ExitCode.ok
    }

    // The overlaps refer to the profile table, so they come after it.
    let overlaps = report.sections.filter { $0.title == overlapsTitle }
    for (index, section) in report.sections.filter({ $0.title != overlapsTitle }).enumerated() {
        print(index == 0 ? section.title : "\n" + section.title)
        for check in section.checks { check.emit() }
    }
    if !report.profiles.isEmpty {
        print("\nProfiles")
        printDoctorProfileTable(report.profiles)
    }
    for section in overlaps {
        print("\n" + section.title)
        for check in section.checks { check.emit() }
    }

    let (failures, warnings) = (report.failures, report.warnings)
    print("")
    if failures > 0 {
        print("Found \(failures) problem\(failures == 1 ? "" : "s")\(warnings > 0 ? " and \(warnings) warning\(warnings == 1 ? "" : "s")" : "").")
        return ExitCode.failure
    }
    if warnings > 0 {
        print("\(warnings) warning\(warnings == 1 ? "" : "s"); ready to connect.")
    } else {
        print("All checks passed.")
    }
    return ExitCode.ok
}
