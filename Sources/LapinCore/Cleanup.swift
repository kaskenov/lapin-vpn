import Foundation

public struct StaleHostsEntry: Equatable {
    public let entry: HostsEntry
    /// False when the tunnel interface is gone; true when it exists but no connected lapin profile uses it.
    public let interfaceExists: Bool

    public init(entry: HostsEntry, interfaceExists: Bool) {
        self.entry = entry
        self.interfaceExists = interfaceExists
    }
}

/// vpn-slice entries whose tunnel is gone, or exists but belongs to no connected lapin profile.
/// `lapinInterfaces` are the interfaces of connected profiles; when any connected profile's
/// interface is unknown (`allLapinInterfacesKnown` false), entries of existing interfaces are kept.
public func staleHostsEntries(
    _ entries: [HostsEntry],
    lapinInterfaces: Set<String>,
    allLapinInterfacesKnown: Bool,
    interfaceExists: (String) -> Bool = interfaceExists
) -> [StaleHostsEntry] {
    entries.compactMap { entry in
        let exists = interfaceExists(entry.interface)
        if !exists { return StaleHostsEntry(entry: entry, interfaceExists: false) }
        if allLapinInterfacesKnown, !lapinInterfaces.contains(entry.interface) {
            return StaleHostsEntry(entry: entry, interfaceExists: true)
        }
        return nil
    }
}

/// The current `/etc/hosts` and its stale vpn-slice entries.
public func findStaleHostsEntries() -> (hosts: String, stale: [StaleHostsEntry]) {
    let text = readHostsFile()
    let entries = vpnSliceEntries(inHosts: text)
    guard !entries.isEmpty else { return (text, []) }

    let routes = readRoutingTable()
    var lapinInterfaces: Set<String> = []
    var allKnown = true
    for name in profileNames() where isConnected(named: name) {
        let state = readSessionState(named: name)
        var interface = state?.interface
        if state == nil, let profile = try? loadProfile(named: name) {
            interface = detectTunnelInterface(for: profile, named: name, routes: routes, hosts: entries, candidates: nil)
        }
        if let interface { lapinInterfaces.insert(interface) } else { allKnown = false }
    }
    return (text, staleHostsEntries(entries, lapinInterfaces: lapinInterfaces, allLapinInterfacesKnown: allKnown))
}

/// Replaces `/etc/hosts` with `updated` in one `sudo` call, holding the same flock vpn-slice
/// takes while it writes. Refuses if the file no longer matches `original`.
/// `path` and `asRoot` exist for tests.
public func replaceHostsFile(original: String, updated: String, path: String = hostsFilePath, asRoot: Bool = true) throws {
    let directory = FileManager.default.temporaryDirectory
    let token = UUID().uuidString
    let originalURL = directory.appendingPathComponent("lapin-hosts-\(token).orig")
    let updatedURL = directory.appendingPathComponent("lapin-hosts-\(token).new")
    defer {
        try? FileManager.default.removeItem(at: originalURL)
        try? FileManager.default.removeItem(at: updatedURL)
    }
    try Data(original.utf8).write(to: originalURL)
    try Data(updated.utf8).write(to: updatedURL)

    // `cat >` rewrites the file in place, keeping its owner, mode, and inode.
    // lockf needs -k: without it, lockf deletes the lock file (here /etc/hosts) afterwards.
    let script = #"cmp -s "$1" "$3" || exit 3; cat "$2" > "$3""#
    let command = [
        "/usr/bin/lockf", "-k", "-t", "10", path,
        "/bin/sh", "-c", script, "sh", originalURL.path, updatedURL.path, path,
    ]
    let pid = asRoot
        ? try spawn("/usr/bin/sudo", command)
        : try spawn(command[0], Array(command.dropFirst()), quiet: true)
    switch waitForExit(pid) {
    case 0: return
    case 3: throw LapinError("\(path) changed meanwhile; nothing removed. Run 'lapin cleanup' again.")
    case 75: throw LapinError("\(path) is locked by another program; nothing removed. Try again.")
    case let status: throw LapinError("Could not update \(path) (exit status \(status)).")
    }
}
