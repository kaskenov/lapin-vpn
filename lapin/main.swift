import Foundation
import Security

/// The release version; bump it together with the git tag.
let version = "0.1.0"

// MARK: - Configuration

/// A VPN profile loaded from `~/.config/lapin/<profile>.json`.
struct Profile: Decodable {
    let host: String
    let username: String
    let keychainAccount: String
    let keychainService: String
    /// Subnets (CIDR) routed through the VPN.
    let routes: [String]
    /// Exact hostnames resolved via the VPN's DNS at connect time, added to /etc/hosts and routed.
    let hosts: [String]

    // Optional overrides; defaults are applied when omitted.
    let `protocol`: String?
    let openconnectPath: String?
    let vpnSlicePath: String?
    /// Script that answers GlobalProtect HIP checks; "" turns it off.
    let hipReport: String?
    /// Log in again when openconnect gives up on the session (e.g. "Cookie was rejected").
    let reconnect: Bool?
    /// Passed to openconnect as-is, before the host.
    let openconnectArguments: [String]?

    var resolvedProtocol: String { `protocol` ?? "gp" }
    var resolvedOpenconnectPath: String { openconnectPath ?? defaultOpenconnectPath }
    var resolvedVpnSlicePath: String { vpnSlicePath ?? defaultVpnSlicePath }
    var resolvedReconnect: Bool { reconnect ?? true }

    /// Without a HIP report many GlobalProtect gateways drop the session at the first HIP check,
    /// so `gp` profiles use openconnect's bundled hipreport.sh unless told otherwise.
    var resolvedHipReport: String? {
        if let hipReport { return hipReport.isEmpty ? nil : hipReport }
        guard resolvedProtocol == "gp" else { return nil }
        return FileManager.default.isExecutableFile(atPath: defaultBundledHipReportPath)
            ? defaultBundledHipReportPath : nil
    }
}

struct LapinError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

let configDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/lapin", isDirectory: true)

/// Subcommand names; reserved so `lapin <profile>` can never be mistaken for a command.
let commandNames: Set<String> = ["connect", "create", "edit", "password", "list", "remove", "doctor", "help"]

let defaultOpenconnectPath = "/opt/homebrew/bin/openconnect"
let defaultVpnSlicePath = "/opt/homebrew/bin/vpn-slice"
let defaultBundledHipReportPath = "/opt/homebrew/opt/openconnect/libexec/openconnect/hipreport.sh"

func profileURL(named name: String) throws -> URL {
    // Profile names map directly to file names, so keep them to a single path component.
    guard !name.isEmpty, !name.contains("/"), !name.hasPrefix("."), !name.hasPrefix("-") else {
        throw LapinError("Invalid profile name '\(name)'.")
    }
    guard !commandNames.contains(name) else {
        throw LapinError("'\(name)' is a command name and can't be used as a profile.")
    }
    return configDirectory.appendingPathComponent("\(name).json")
}

func loadProfile(named name: String) throws -> Profile {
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
    return profile
}

func describe(_ error: DecodingError) -> String {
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

func profileTemplate(named name: String) -> String {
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

/// Writes a new profile from the template, then opens it for editing.
func createProfile(named name: String) throws -> Int32 {
    let url = try profileURL(named: name)
    guard !FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' already exists. Change it with 'lapin edit \(name)'.")
    }
    try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
    try Data(profileTemplate(named: name).utf8).write(to: url, options: .withoutOverwriting)
    print("Created \(url.path) from template.")

    let status = try editProfile(named: name)
    if status == 0 {
        print("Next: save the VPN password with 'lapin password \(name)'.")
    }
    return status
}

/// Opens an existing profile in `$EDITOR` (falling back to nano), then validates it.
func editProfile(named name: String) throws -> Int32 {
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found. Create it with 'lapin create \(name)'.")
    }

    let environmentEditor = ProcessInfo.processInfo.environment["EDITOR"] ?? ""
    let editor = environmentEditor.isEmpty ? "nano" : environmentEditor

    // Run through the shell so EDITOR values with arguments (e.g. "code -w") work; the path is passed as $1.
    let pid = try spawn("/bin/sh", ["-c", "\(editor) \"$1\"", "sh", url.path])
    let status = waitForExit(pid)
    guard status == 0 else { return status }

    do {
        _ = try loadProfile(named: name)
    } catch {
        fputs("lapin: warning: \(error)\n", stderr)
    }
    return 0
}

/// Parses the profile argument of a command: a positional `<name>`, or the undocumented
/// `--config=<name>` / `--config <name>` / `-c <name>` for scripts. Returns nil if none was given.
func profileArgument(from arguments: [String]) throws -> String? {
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
func profileNames() -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: configDirectory.path)) ?? []
    return files
        .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }
        .map { String($0.dropLast(".json".count)) }
        .sorted()
}

// MARK: - Doctor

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
    case true:
        var touchIdDetail = " via sudo_local"
        if let sudoLocal = try? String(contentsOf: URL(fileURLWithPath: "/etc/pam.d/sudo_local"), encoding: .utf8),
           sudoLocal.contains("pam_reattach") {
            touchIdDetail += " (includes pam_reattach for IDE/tmux)"
        }
        record(.ok("Touch ID (or Apple Watch) is enabled for sudo\(touchIdDetail)"))
    case false:
        record(.warn("Touch ID for sudo is off; uncomment pam_tid.so in /etc/pam.d/sudo_local if you want it"))
    case nil:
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

func listProfiles() -> Int32 {
    let names = profileNames()
    guard !names.isEmpty else {
        print("No profiles yet. Create one with 'lapin create <profile>'.")
        return 0
    }
    let width = names.map(\.count).max() ?? 0
    for name in names {
        let padded = name.padding(toLength: width, withPad: " ", startingAt: 0)
        do {
            let profile = try loadProfile(named: name)
            let mark = hasPassword(for: profile) ? "✓" : "✗ no password"
            let state = isConnected(named: name) ? "  ● connected" : ""
            print("  \(padded)  \(profile.host)  \(mark)\(state)")
        } catch {
            print("  \(padded)  invalid: \(error)")
        }
    }
    return 0
}

/// Deletes the profile file and its keychain password after confirmation.
func removeProfile(named name: String) throws -> Int32 {
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found.")
    }
    guard !isConnected(named: name) else {
        throw LapinError("Profile '\(name)' is connected. Disconnect it (Ctrl+C in its terminal) first.")
    }
    // A broken profile can still be removed; only the keychain cleanup needs it to parse.
    let profile = try? loadProfile(named: name)

    print("Remove profile '\(name)' and its saved password? [y/N] ", terminator: "")
    fflush(stdout)
    guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else {
        print("Cancelled.")
        return 1
    }

    if let profile {
        try deletePassword(for: profile)
    } else {
        fputs("lapin: warning: profile is invalid, so its keychain password (if any) was left in place.\n", stderr)
    }
    try FileManager.default.removeItem(at: url)
    try? FileManager.default.removeItem(at: lockURL(named: name))
    print("Removed '\(name)'.")
    return 0
}

// MARK: - Keychain

/// Identifies the profile's generic-password item in the login keychain.
func keychainItem(for profile: Profile) -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: profile.keychainService,
        kSecAttrAccount as String: profile.keychainAccount,
    ]
}

func readPassword(for profile: Profile, named name: String) throws -> String {
    var query = keychainItem(for: profile)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess else {
        if status == errSecItemNotFound {
            throw LapinError("No saved password for '\(name)'. Run 'lapin password \(name)' first.")
        }
        throw LapinError("Keychain read failed: \(keychainMessage(status))")
    }
    guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
        throw LapinError("Keychain item does not contain a UTF-8 password.")
    }
    return password
}

func storePassword(_ password: String, for profile: Profile) throws {
    let match = keychainItem(for: profile)
    let data = Data(password.utf8)

    // Update in place if the item already exists, otherwise add it.
    var status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
        var item = match
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "lapin: \(profile.host)"
        status = SecItemAdd(item as CFDictionary, nil)
    }
    guard status == errSecSuccess else {
        throw LapinError("Keychain write failed: \(keychainMessage(status))")
    }
}

/// Checks for the item without reading its data, so it never triggers a keychain access prompt.
func hasPassword(for profile: Profile) -> Bool {
    SecItemCopyMatching(keychainItem(for: profile) as CFDictionary, nil) == errSecSuccess
}

func deletePassword(for profile: Profile) throws {
    let status = SecItemDelete(keychainItem(for: profile) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
        throw LapinError("Keychain delete failed: \(keychainMessage(status))")
    }
}

func keychainMessage(_ status: OSStatus) -> String {
    (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
}

/// Prompts on the terminal without echoing input.
func promptSecret(_ prompt: String) throws -> String {
    var buffer = [CChar](repeating: 0, count: 1024)
    guard readpassphrase(prompt, &buffer, buffer.count, RPP_REQUIRE_TTY) != nil else {
        throw LapinError("Could not read password from terminal.")
    }
    defer { buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return String(cString: buffer)
}

// MARK: - Concurrent connections

/// An IPv4 or IPv6 subnet parsed from CIDR notation; a bare address is treated as a single host.
struct Network {
    let bytes: [UInt8]
    let prefixLength: Int

    init?(_ string: String) {
        let parts = string.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let address = String(parts[0])
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if inet_pton(AF_INET, address, &ipv4) == 1 {
            bytes = withUnsafeBytes(of: &ipv4) { Array($0) }
        } else if inet_pton(AF_INET6, address, &ipv6) == 1 {
            bytes = withUnsafeBytes(of: &ipv6) { Array($0) }
        } else {
            return nil
        }
        let maxLength = bytes.count * 8
        if parts.count == 2 {
            guard let length = Int(parts[1]), (0...maxLength).contains(length) else { return nil }
            prefixLength = length
        } else {
            prefixLength = maxLength
        }
    }

    /// Two subnets overlap when they agree on every bit of the shorter prefix.
    func overlaps(_ other: Network) -> Bool {
        guard bytes.count == other.bytes.count else { return false }
        var remaining = min(prefixLength, other.prefixLength)
        for (lhs, rhs) in zip(bytes, other.bytes) where remaining > 0 {
            let mask: UInt8 = remaining >= 8 ? 0xFF : 0xFF << (8 - remaining)
            if lhs & mask != rhs & mask { return false }
            remaining -= 8
        }
        return true
    }
}

/// A connected profile holds an exclusive flock on this file. The kernel releases it when
/// lapin exits for any reason, so a crash never leaves a profile stuck as "connected".
func lockURL(named name: String) -> URL {
    configDirectory.appendingPathComponent(".\(name).lock")
}

/// Returns the locked file descriptor; keep it open for as long as the connection runs.
func acquireConnectionLock(named name: String) throws -> Int32 {
    let descriptor = open(lockURL(named: name).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
        throw LapinError("Could not create lock file: \(String(cString: strerror(errno)))")
    }
    // Retry briefly: another lapin may be probing the lock with isConnected(named:) right now.
    for attempt in 0..<5 {
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
        if attempt < 4 { usleep(100_000) }
    }
    close(descriptor)
    throw LapinError("Profile '\(name)' is already connected in another terminal.")
}

func isConnected(named name: String) -> Bool {
    let descriptor = open(lockURL(named: name).path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    // Closing the descriptor drops the shared lock again if we got it.
    defer { close(descriptor) }
    return flock(descriptor, LOCK_SH | LOCK_NB) != 0
}

/// Warns about routes, hosts or logins shared with profiles that are already connected.
func warnAboutConflicts(with profile: Profile, named name: String) {
    func warn(_ message: String) { fputs("lapin: warning: \(message)\n", stderr) }

    for otherName in profileNames() where otherName != name && isConnected(named: otherName) {
        guard let other = try? loadProfile(named: otherName) else { continue }

        if other.host.caseInsensitiveCompare(profile.host) == .orderedSame && other.username == profile.username {
            warn("'\(otherName)' is connected to the same gateway as the same user; the gateway may disconnect it.")
        }
        for route in profile.routes {
            guard let network = Network(route) else { continue }
            for otherRoute in other.routes where Network(otherRoute).map(network.overlaps) == true {
                warn("route \(route) overlaps \(otherRoute) from connected profile '\(otherName)'; traffic in the overlap goes through whichever tunnel connected last.")
            }
        }
        let sharedHosts = Set(profile.hosts.map { $0.lowercased() }).intersection(other.hosts.map { $0.lowercased() })
        for host in sharedHosts.sorted() {
            warn("host \(host) is also in connected profile '\(otherName)'; /etc/hosts will use whichever entry comes first.")
        }
    }
}

// MARK: - Connecting

/// Quotes a value for `/bin/sh`, which openconnect uses to run the `-s` script.
func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// State shared between the reconnect loop and the signal handlers.
final class ConnectionState {
    private let lock = NSLock()
    private var stopped = false
    private var currentPid: pid_t = 0
    private let wakeUp = DispatchSemaphore(value: 0)

    var isStopped: Bool { lock.withLock { stopped } }

    func setPid(_ pid: pid_t) { lock.withLock { currentPid = pid } }

    /// Marks the connection as finished by the user and interrupts a pending reconnect delay.
    func stop(forwarding signal: Int32? = nil) {
        let pid = lock.withLock { () -> pid_t in
            stopped = true
            return currentPid
        }
        if let signal, pid > 0 { kill(pid, signal) }
        wakeUp.signal()
    }

    /// Sleeps for the delay; returns false if the user stopped the connection meanwhile.
    func waitBeforeReconnect(seconds: Int) -> Bool {
        _ = wakeUp.wait(timeout: .now() + .seconds(seconds))
        return !isStopped
    }
}

func connect(_ profile: Profile, named name: String) throws -> Int32 {
    let hipReport = profile.resolvedHipReport
    for path in [profile.resolvedOpenconnectPath, profile.resolvedVpnSlicePath] + [hipReport].compactMap({ $0 }) {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw LapinError("Not executable: \(path)")
        }
    }

    // Held until lapin exits; the descriptor is intentionally never closed.
    _ = try acquireConnectionLock(named: name)
    warnAboutConflicts(with: profile, named: name)

    // Read the keychain as the current user before escalating to root.
    let password = try readPassword(for: profile, named: name)

    let script = ([profile.resolvedVpnSlicePath] + profile.routes + profile.hosts)
        .map(shellQuote)
        .joined(separator: " ")

    var arguments = [
        profile.resolvedOpenconnectPath,
        "--protocol=\(profile.resolvedProtocol)",
        "-u", profile.username,
        "--passwd-on-stdin",
        "-s", script,
    ]
    if let hipReport {
        // openconnect runs as root; the report script doesn't need to.
        arguments += ["--csd-wrapper=\(hipReport)", "--csd-user=\(NSUserName())"]
    }
    arguments += profile.openconnectArguments ?? []
    arguments.append(profile.host)

    // Ctrl+C reaches the whole foreground process group, so sudo/openconnect get it directly.
    // lapin installs no-op handlers (reset to default in the child) so it stays alive
    // until openconnect has finished tearing down routes and DNS.
    signal(SIGINT) { _ in }
    signal(SIGTERM) { _ in }

    // The main thread is blocked in waitpid, so the handlers run on a background queue.
    let state = ConnectionState()
    let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    intSource.setEventHandler { state.stop() }
    intSource.resume()
    // A SIGTERM sent only to lapin (not the whole group) is forwarded; sudo relays it to openconnect.
    let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    termSource.setEventHandler { state.stop(forwarding: SIGTERM) }
    termSource.resume()

    // Keep sudo's timestamp fresh so a reconnect hours later doesn't wait for the Mac password.
    let sudoKeepAlive = DispatchSource.makeTimerSource(queue: .global())
    if profile.resolvedReconnect {
        sudoKeepAlive.schedule(deadline: .now() + 60, repeating: 60)
        sudoKeepAlive.setEventHandler {
            if let pid = try? spawn("/usr/bin/sudo", ["-n", "-v"], quiet: true) { _ = waitForExit(pid) }
        }
        sudoKeepAlive.resume()
    }

    var hasConnected = false
    var failedAttempts = 0
    while true {
        let startedAt = Date()
        let pid = try startOpenconnect(arguments, password: password)
        state.setPid(pid)
        let status = waitForExit(pid)
        state.setPid(0)

        guard profile.resolvedReconnect, !state.isStopped else { return status }

        // A session that ended within a minute most likely never worked (wrong password, bad host),
        // so the first attempt isn't retried and repeated quick failures eventually give up.
        let lasted = Date().timeIntervalSince(startedAt) >= 60
        if lasted {
            hasConnected = true
            failedAttempts = 0
        } else {
            failedAttempts += 1
        }
        guard hasConnected, failedAttempts < 10 else {
            if hasConnected { fputs("lapin: giving up after \(failedAttempts) failed reconnects.\n", stderr) }
            return status
        }

        let delay = min(5 << min(failedAttempts, 4), 60)
        fputs("lapin: connection lost (openconnect exited with \(status)); reconnecting in \(delay)s. Ctrl+C to stop.\n", stderr)
        guard state.waitBeforeReconnect(seconds: delay) else { return status }
    }
}

/// Starts `sudo openconnect …` and hands it the VPN password on stdin.
func startOpenconnect(_ arguments: [String], password: String) throws -> pid_t {
    // sudo prompts for the Mac password on /dev/tty, so stdin carries only the VPN password.
    var pipeEnds: [Int32] = [0, 0]
    guard pipe(&pipeEnds) == 0 else {
        throw LapinError("Could not create pipe: \(String(cString: strerror(errno)))")
    }
    let (readEnd, writeEnd) = (pipeEnds[0], pipeEnds[1])

    let pid: pid_t
    do {
        pid = try spawn("/usr/bin/sudo", arguments, standardInput: readEnd)
    } catch {
        close(readEnd)
        close(writeEnd)
        throw error
    }
    close(readEnd)

    let line = Array((password + "\n").utf8)
    _ = line.withUnsafeBytes { write(writeEnd, $0.baseAddress, $0.count) }
    close(writeEnd)
    return pid
}

// MARK: - Child processes

/// Starts a program in lapin's own process group with the terminal's stdout/stderr.
///
/// Foundation's `Process` puts each child in a new process group. In a terminal that group is in
/// the background, so the kernel stops nano and sudo (SIGTTOU/SIGTTIN) as soon as they use the
/// terminal, and Ctrl+C never reaches them. posix_spawn without POSIX_SPAWN_SETPGROUP avoids that.
/// `quiet` sends stdout/stderr to /dev/null instead, for background helpers.
func spawn(_ path: String, _ arguments: [String], standardInput: Int32? = nil, quiet: Bool = false) throws -> pid_t {
    var fileActions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    if let standardInput {
        posix_spawn_file_actions_adddup2(&fileActions, standardInput, STDIN_FILENO)
    } else {
        posix_spawn_file_actions_addinherit_np(&fileActions, STDIN_FILENO)
    }
    if quiet {
        posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
    } else {
        posix_spawn_file_actions_addinherit_np(&fileActions, STDOUT_FILENO)
        posix_spawn_file_actions_addinherit_np(&fileActions, STDERR_FILENO)
    }

    // Close every other descriptor in the child, and give it default SIGINT/SIGTERM handling.
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
    var defaultSignals = sigset_t()
    sigemptyset(&defaultSignals)
    sigaddset(&defaultSignals, SIGINT)
    sigaddset(&defaultSignals, SIGTERM)
    posix_spawnattr_setsigdefault(&attributes, &defaultSignals)

    let argv = ([path] + arguments).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }

    var pid: pid_t = 0
    let result = posix_spawn(&pid, path, &fileActions, &attributes, argv, environ)
    guard result == 0 else {
        throw LapinError("Could not start \(path): \(String(cString: strerror(result)))")
    }
    return pid
}

/// Waits for the child and returns its exit code, or 128 + signal number if it was killed.
func waitForExit(_ pid: pid_t) -> Int32 {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
        guard errno == EINTR else { return 1 }
    }
    let signal = status & 0x7f
    return signal == 0 ? (status >> 8) & 0xff : 128 + signal
}

// MARK: - Entry point

func printUsage() {
    print("""
    Usage:
      lapin [profile]               Connect (same as 'lapin connect')
      lapin connect [profile]       Connect using ~/.config/lapin/<profile>.json; Ctrl+C disconnects
      lapin create [profile]        Create a profile from a template and open it in $EDITOR (nano if unset)
      lapin edit [profile]          Open an existing profile in $EDITOR
      lapin password [profile]      Save the profile's VPN password in the keychain
      lapin list                    Show all profiles and whether a password is saved
      lapin doctor                  Check dependencies, profiles, and common misconfiguration
      lapin remove <profile>        Delete the profile and its saved password
      lapin help, -h, --help        Show this help
      lapin --version, -v           Show the version

    [profile] defaults to "default". Profiles live in ~/.config/lapin/.
    Run lapin without sudo; it calls sudo for openconnect itself.

    Getting started:
      lapin create work             # fill in host, username, routes, hosts
      lapin password work
      lapin work
    """)
}

func run() -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())

    // Under sudo the login keychain isn't reachable, so refuse early with a clear message.
    if getuid() == 0 {
        fputs("lapin: run without sudo; it will ask for your password when starting openconnect.\n", stderr)
        return 1
    }

    let commandArguments = Array(arguments.dropFirst())
    do {
        switch arguments.first {
        case "help", "-h", "--help":
            printUsage()
            return 0
        case "--version", "-v":
            print("lapin \(version)")
            return 0
        case "connect":
            let name = try profileArgument(from: commandArguments) ?? "default"
            return try connect(loadProfile(named: name), named: name)
        case "create":
            return try createProfile(named: profileArgument(from: commandArguments) ?? "default")
        case "edit":
            return try editProfile(named: profileArgument(from: commandArguments) ?? "default")
        case "password":
            let name = try profileArgument(from: commandArguments) ?? "default"
            let profile = try loadProfile(named: name)
            let password = try promptSecret("VPN password for \(profile.username)@\(profile.host): ")
            guard !password.isEmpty else { throw LapinError("Empty password, nothing saved.") }
            try storePassword(password, for: profile)
            print("Password for '\(name)' saved in the keychain.")
            return 0
        case "list":
            guard commandArguments.isEmpty else { throw LapinError("'list' takes no arguments.") }
            return listProfiles()
        case "doctor":
            guard commandArguments.isEmpty else { throw LapinError("'doctor' takes no arguments.") }
            return runDoctor()
        case "remove":
            // No default here: removing should always name its target explicitly.
            guard let name = try profileArgument(from: commandArguments) else {
                throw LapinError("Specify the profile to remove: 'lapin remove <profile>'.")
            }
            return try removeProfile(named: name)
        default:
            // `lapin`, `lapin <profile>` or `lapin --config=<profile>`: shorthand for connect.
            let name = try profileArgument(from: arguments) ?? "default"
            return try connect(loadProfile(named: name), named: name)
        }
    } catch {
        fputs("lapin: \(error)\n", stderr)
        return 1
    }
}

exit(run())
