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

/// Reads profile JSON from a file, or from stdin for `-`.
func readJSONArgument(_ source: String) throws -> Data {
    if source == "-" { return FileHandle.standardInput.readDataToEndOfFile() }
    do {
        return try Data(contentsOf: URL(fileURLWithPath: expandingTilde(source)))
    } catch {
        throw LapinError("Could not read \(source): \(error.localizedDescription)")
    }
}

/// `create`/`edit --from-json`: replaces the whole profile after validation.
func writeProfileFromJSON(named name: String, source: String, creating: Bool) throws -> Int32 {
    let warnings = try writeProfile(named: name, readJSONArgument(source), creating: creating)
    for warning in warnings { fputs("lapin: warning: \(warning)\n", stderr) }
    print("\(creating ? "Created" : "Updated") profile '\(name)'.")
    if isConnected(named: name) { print("It's connected; the change takes effect on the next connect.") }
    return 0
}

/// `lapin set <profile> <key> <value…>` and `lapin unset <profile> <key>`.
func setProfileKey(_ arguments: [String], unset: Bool) throws -> Int32 {
    let usage = unset ? "lapin unset <profile> <key>" : "lapin set <profile> <key> <value…>"
    guard arguments.count >= 2, !unset || arguments.count == 2 else {
        throw LapinError("Usage: '\(usage)'.", kind: .usage)
    }
    let (name, key) = (arguments[0], arguments[1])
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found. Create it with 'lapin create \(name)'.")
    }
    let updated = try settingProfileKey(key, to: unset ? nil : Array(arguments.dropFirst(2)), in: Data(contentsOf: url))
    let warnings = try writeProfile(named: name, updated, creating: false)
    for warning in warnings { fputs("lapin: warning: \(warning)\n", stderr) }
    print(unset ? "Removed \(key) from '\(name)'." : "Set \(key) in '\(name)'.")
    if isConnected(named: name) { print("It's connected; the change takes effect on the next connect.") }
    return 0
}

/// Opens an existing profile in `$EDITOR` (falling back to nano), then validates it.
func editProfile(named name: String) throws -> Int32 {
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found. Create it with 'lapin create \(name)'.")
    }

    try requireInteractive(for: "editor", "No terminal for the editor; use 'lapin edit \(name) --from-json -' or 'lapin set'.")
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
        try requireInteractive(for: "password", "No terminal to ask for the password; use 'lapin password \(name) --stdin'.")
        password = try promptSecret("VPN password for \(profile.username)@\(profile.gateway): ")
    }
    guard !password.isEmpty else { throw LapinError("Empty password, nothing saved.") }
    try storePassword(password, for: profile)
    print("Password for '\(name)' saved in the keychain.")
    return 0
}

func listProfiles(json: Bool) throws -> Int32 {
    let names = profileNames()
    if json {
        print(try prettyJSON(ProfileListReport(profiles: names.map(profileListEntry(named:)))))
        return 0
    }
    guard !names.isEmpty else {
        print("No profiles yet. Create one with 'lapin create <profile>'.")
        return 0
    }
    let width = names.map(\.count).max() ?? 0
    for name in names {
        let padded = name.padding(toLength: width, withPad: " ", startingAt: 0)
        let entry = profileListEntry(named: name)
        guard let host = entry.gateway, let password = entry.password else {
            print("  \(padded)  invalid: \(entry.error ?? "unknown error")")
            continue
        }
        let mark: String
        switch password {
        case .command: mark = "✓ password from command"
        case .keychain: mark = "✓"
        case .none: mark = "✗ no password"
        }
        let state = !entry.connected ? "" : entry.background ? "  ● connected in the background" : "  ● connected"
        print("  \(padded)  \(host)  \(mark)\(state)")
    }
    return 0
}

/// Deletes the profile file and its keychain password after confirmation.
func removeProfile(named name: String, skipQuestion: Bool) throws -> Int32 {
    let url = try profileURL(named: name)
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw LapinError("Profile '\(name)' not found.")
    }
    guard !isConnected(named: name) else {
        throw LapinError("Profile '\(name)' is connected. Disconnect it first: 'lapin down \(name)'.")
    }
    // A broken profile can still be removed; only the keychain cleanup needs it to parse.
    let profile = try? loadProfile(named: name)

    if !skipQuestion {
        try requireInteractive(for: "confirmation", "Removing '\(name)' needs confirmation; add -y to skip the question.")
        print("Remove profile '\(name)' and its saved password? [y/N] ", terminator: "")
        fflush(stdout)
        guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else {
            print("Cancelled.")
            return 1
        }
    }

    if let profile {
        try deletePassword(for: profile)
    } else {
        fputs("lapin: warning: profile is invalid, so its keychain password (if any) was left in place.\n", stderr)
    }
    try FileManager.default.removeItem(at: url)
    try? FileManager.default.removeItem(at: lockURL(named: name))
    try? FileManager.default.removeItem(at: stateURL(named: name))
    try? FileManager.default.removeItem(at: eventsURL(named: name))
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

/// Removes vpn-slice `/etc/hosts` entries left behind by tunnels that are gone, and lapin's
/// resolver files of profiles that aren't connected.
func cleanup(skipQuestion: Bool) throws -> Int32 {
    let (hosts, stale) = findStaleHostsEntries()
    let staleResolvers = staleResolverFiles()
    guard !stale.isEmpty || !staleResolvers.isEmpty else {
        print("No stale vpn-slice entries in /etc/hosts and no stale lapin files in \(resolverDirectory).")
        return 0
    }

    let count = "\(stale.count) stale vpn-slice entr\(stale.count == 1 ? "y" : "ies")"
    if !stale.isEmpty {
        print("Found \(count) in /etc/hosts:")
        for item in stale {
            let entry = item.entry
            let reason = item.interfaceExists
                ? "\(entry.interface) belongs to no connected lapin profile"
                : "\(entry.interface) is gone"
            print("  \(entry.address) \(entry.names.joined(separator: " "))  (\(reason))")
        }
    }
    if !staleResolvers.isEmpty {
        print("Found \(staleResolvers.count) stale DNS setting\(staleResolvers.count == 1 ? "" : "s") in \(resolverDirectory):")
        for file in staleResolvers {
            print("  \(file.domain)  ('\(file.profile)' isn't connected)")
        }
    }

    let total = stale.count + staleResolvers.count
    if !skipQuestion {
        try requireInteractive(for: "confirmation", "Removing them needs confirmation; add -y to skip the question.")
        print("Remove \(total == 1 ? "it" : "them")? sudo will ask for your Mac password. [y/N] ", terminator: "")
        fflush(stdout)
        guard let answer = readLine()?.lowercased(), answer == "y" || answer == "yes" else {
            print("Cancelled.")
            return 1
        }
    }
    if !stale.isEmpty {
        try replaceHostsFile(original: hosts, updated: removingLines(Set(stale.map(\.entry.line)), from: hosts))
        print("Removed \(count).")
    }
    if !staleResolvers.isEmpty {
        let removed = try removeStaleResolverFiles(staleResolvers)
        print("Removed DNS settings for \(removed.joined(separator: ", ")).")
    }
    return 0
}
