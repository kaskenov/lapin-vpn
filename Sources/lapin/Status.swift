import Foundation
import LapinCore

/// `lapin status [profile] [--verify] [--json]`.
func showStatus(named name: String?, verify: Bool, json: Bool) throws -> Int32 {
    let names: [String]
    if let name {
        _ = try loadProfile(named: name)
        names = [name]
    } else {
        names = profileNames().filter(isConnected(named:))
    }
    let report = currentStatus(of: names)

    if json {
        print(try prettyJSON(report))
    } else if report.profiles.isEmpty {
        print("No profiles are connected.")
    } else {
        for (index, status) in report.profiles.enumerated() {
            if index > 0 { print("") }
            printStatus(status)
        }
    }

    if let name, report.profiles.first?.connected != true {
        if !json { fputs("lapin: '\(name)' is not connected.\n", stderr) }
        return ExitCode.notConnected
    }
    if verify, !report.profiles.allSatisfy(\.verified) {
        if !json { fputs("lapin: some routes, hosts, or domains don't go through their tunnel.\n", stderr) }
        return 1
    }
    return 0
}

/// `lapin status [profile] --watch [--json]`: the current state of connected profiles, then one
/// line per change until Ctrl+C.
func watchStatus(named name: String?, json: Bool) throws -> Int32 {
    if let name { _ = try profileURL(named: name) }
    let follower = EventFollower()
    var events = follower.currentState()
    while true {
        for event in events where name == nil || event.profile == name {
            print(json ? try event.jsonLine() : describe(event))
        }
        fflush(stdout)
        usleep(500_000)
        events = follower.poll()
    }
}

private func describe(_ event: ConnectionEvent) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    let what: String
    switch event.event {
    case .connecting: what = "connecting"
    case .connected: what = "connected" + (event.interface.map { " (\($0))" } ?? "")
    case .lost: what = "connection lost"
    case .reconnecting: what = "reconnecting"
    case .gaveUp: what = "gave up reconnecting"
    case .needsInput: what = "waiting for " + (event.input == "otp" ? "a one-time code ('lapin otp \(event.profile)')" : event.input ?? "input")
    case .disconnected: what = "disconnected" + (event.exitCode.map { $0 == 0 ? "" : " (exit code \($0))" } ?? " (lapin ended unexpectedly)")
    }
    return "\(formatter.string(from: event.time))  \(event.profile)  \(what)"
}

private func printStatus(_ status: ProfileStatus) {
    guard status.connected else {
        print("\(status.name)  not connected")
        return
    }
    var header = "\(status.name)  ● connected" + (status.background == true ? " in the background" : "")
    if let startedAt = status.startedAt {
        header += " since \(clockTime(startedAt)) (\(duration(since: startedAt)))"
    }
    if let reconnects = status.reconnects, reconnects > 0 {
        header += ", \(reconnects) reconnect\(reconnects == 1 ? "" : "s")"
        if let session = status.sessionStartedAt {
            header += ", this session \(duration(since: session))"
        }
    }
    print(header)
    if let error = status.error {
        print("  invalid profile: \(error)")
        return
    }

    let label = { (text: String) in text.padding(toLength: 11, withPad: " ", startingAt: 0) }
    if let interface = status.interface {
        print("  \(label("interface"))\(interface)\(status.address.map { "  \($0)" } ?? "")")
    } else {
        print("  \(label("interface"))not detected yet")
    }

    var lines: [String] = []
    for route in status.routes {
        let bypass = route.route.hasPrefix("%")
        let target: String
        if let interface = route.interface {
            target = bypass ? (route.ok ? "bypass via \(interface)" : "still via \(interface)") : "via \(interface)"
        } else {
            target = "no route"
        }
        lines.append("\(route.ok ? "✓" : "✗") \(route.route)  \(target)")
    }
    printSection("routes", lines, label: label)

    lines = []
    for host in status.hosts {
        let names = host.names.joined(separator: " ")
        let target = host.ok ? "" : "  via \(host.interface ?? "no route")"
        lines.append("\(host.ok ? "✓" : "✗") \(names)  \(host.address)\(target)")
    }
    for missing in status.missingHosts {
        lines.append("✗ \(missing)  not in /etc/hosts")
    }
    printSection("hosts", lines, label: label)

    lines = status.domains.map { domain in
        let servers = domain.nameservers.joined(separator: ", ")
        switch (domain.problem, domain.excluded) {
        case (nil, true): return "✓ \(domain.domain)  excluded · \(servers)"
        case (nil, false): return "✓ \(domain.domain)  \(servers)"
        case (.foreign, _): return "✗ \(domain.domain)  /etc/resolver/\(domain.domain) belongs to another program"
        case (.profile, _): return "✗ \(domain.domain)  resolves through another connected profile"
        case (.interface, _): return "✗ \(domain.domain)  resolver file is for another tunnel"
        case (.route, true): return "✗ \(domain.domain)  excluded but still uses the VPN's DNS (\(servers))"
        case (.route, false): return "✗ \(domain.domain)  \(servers) not routed through the tunnel"
        case (.missing, true): return "✗ \(domain.domain)  excluded but has no resolver file"
        case (.missing, false): return "✗ \(domain.domain)  no resolver file (the gateway may have sent no DNS servers)"
        }
    }
    printSection("domains", lines, label: label)
}

private func printSection(_ title: String, _ lines: [String], label: (String) -> String) {
    for (index, line) in lines.enumerated() {
        print("  \(label(index == 0 ? title : ""))\(line)")
    }
}

private func clockTime(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MMM d HH:mm"
    return formatter.string(from: date)
}

private func duration(since date: Date) -> String {
    let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h \(minutes % 60)m" }
    return "\(hours / 24)d \(hours % 24)h"
}
