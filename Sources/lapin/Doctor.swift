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

func runDoctor() -> Int32 {
    var failures = 0
    var warnings = 0

    func record(_ line: DoctorLine) {
        line.emit()
        if line.isFailure { failures += 1 }
        if case .warn = line { warnings += 1 }
    }

    print("VPN tools (default Homebrew paths)")
    switch homebrewPrefix.source {
    case .environment: record(.ok("Homebrew prefix: \(homebrewPrefix.path) (from $HOMEBREW_PREFIX)"))
    case .standardLocation: record(.ok("Homebrew prefix: \(homebrewPrefix.path)"))
    case .brewCommand: record(.ok("Homebrew prefix: \(homebrewPrefix.path) (from brew --prefix)"))
    case .fallback: record(.warn("Homebrew not found; assuming \(homebrewPrefix.path) (install from https://brew.sh)"))
    }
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

    print("\n/etc/hosts")
    let stale = findStaleHostsEntries().stale
    if stale.isEmpty {
        record(.ok("no stale vpn-slice entries"))
    } else {
        let interfaces = Set(stale.map(\.entry.interface)).sorted().joined(separator: ", ")
        record(.warn("\(stale.count) stale vpn-slice entr\(stale.count == 1 ? "y" : "ies") from \(interfaces); run 'lapin cleanup'"))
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