import Foundation
import LapinCore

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
        _ = try loadProfilePrintingWarnings(named: name)
    } catch {
        fputs("lapin: warning: \(error)\n", stderr)
    }
    return 0
}

/// Loads the profile and prints its non-fatal warnings (unknown keys) to stderr.
func loadProfilePrintingWarnings(named name: String) throws -> Profile {
    let (profile, warnings) = try loadProfileWithWarnings(named: name)
    for warning in warnings {
        fputs("lapin: warning: \(warning)\n", stderr)
    }
    return profile
}

/// Saves the VPN password typed on the terminal, or the first line of stdin with `--stdin`.
func savePassword(named name: String, fromStandardInput: Bool) throws -> Int32 {
    let profile = try loadProfile(named: name)
    guard profile.passwordCommand == nil else {
        throw LapinError("'\(name)' reads its password from passwordCommand; nothing to save.")
    }
    guard keychainItem(for: profile) != nil else {
        throw LapinError("'\(name)' has no keychainService and keychainAccount to save the password under.")
    }
    let password: String
    if fromStandardInput {
        guard let line = readLine(strippingNewline: true) else {
            throw LapinError("No password on stdin, nothing saved.")
        }
        password = line
    } else {
        password = try promptSecret("VPN password for \(profile.username)@\(profile.host): ")
    }
    guard !password.isEmpty else { throw LapinError("Empty password, nothing saved.") }
    try storePassword(password, for: profile)
    print("Password for '\(name)' saved in the keychain.")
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
            let mark = profile.passwordCommand != nil ? "✓ password from command"
                : hasPassword(for: profile) ? "✓" : "✗ no password"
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
    try? FileManager.default.removeItem(at: stateURL(named: name))
    print("Removed '\(name)'.")
    return 0
}
func copyOrRename(from source: String, to target: String, rename: Bool) throws -> Int32 {
    let result = rename
        ? try renameProfile(from: source, to: target)
        : try copyProfile(from: source, to: target)
    let verb = rename ? "Renamed" : "Copied"
    print("\(verb) '\(source)' to '\(target)'\(result == .usesCommand ? "" : " (keychainService \(defaultKeychainService(named: target)))").")
    switch result {
    case .copied:
        print(rename ? "Moved the saved password to the new keychain item." : "Copied the saved password to the new keychain item.")
    case .noneSaved:
        print("'\(source)' had no saved password. Save one with 'lapin password \(target)'.")
    case .usesCommand:
        print("Both profiles read the password from passwordCommand.")
    }
    return 0
}

/// Removes vpn-slice `/etc/hosts` entries left behind by tunnels that are gone.
func cleanup(skipQuestion: Bool) throws -> Int32 {
    let (hosts, stale) = findStaleHostsEntries()
    guard !stale.isEmpty else {
        print("No stale vpn-slice entries in /etc/hosts.")
        return 0
    }

    let count = "\(stale.count) stale vpn-slice entr\(stale.count == 1 ? "y" : "ies")"
    print("Found \(count) in /etc/hosts:")
    for item in stale {
        let entry = item.entry
        let reason = item.interfaceExists
            ? "\(entry.interface) belongs to no connected lapin profile"
            : "\(entry.interface) is gone"
        print("  \(entry.address) \(entry.names.joined(separator: " "))  (\(reason))")
    }

    if !skipQuestion {
        print("Remove \(stale.count == 1 ? "it" : "them")? sudo will ask for your Mac password. [y/N] ", terminator: "")
        fflush(stdout)
        guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else {
            print("Cancelled.")
            return 1
        }
    }
    try replaceHostsFile(original: hosts, updated: removingLines(Set(stale.map(\.entry.line)), from: hosts))
    print("Removed \(count).")
    return 0
}
