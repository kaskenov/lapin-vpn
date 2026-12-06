import Foundation

// Split DNS: while a profile with `domains` is connected, `/etc/resolver/<domain>` sends lookups
// under that domain to the DNS servers the gateway pushed (see `man 5 resolver`). When
// `systemDnsForGateway` is on, the gateway hostname gets a more specific resolver file with the
// Mac's normal DNS, so macOS prefers it over the parent domain. openconnect runs
// `lapin __vpnc-script` as root before vpn-slice; it writes the files on connect and removes them
// on disconnect. lapin's files start with `# lapin <profile> <interface>`; other files are never touched.

public let resolverDirectory = "/etc/resolver"

private let resolverMarker = "# lapin "

/// The domain in lowercase without a trailing dot, or nil if it isn't a DNS domain name.
/// Domains name files in `/etc/resolver`, so this also keeps them to one path component.
public func normalizedDomain(_ domain: String) -> String? {
    var name = domain.lowercased()
    if name.hasSuffix(".") { name.removeLast() }
    guard (1...253).contains(name.utf8.count) else { return nil }
    let labels = name.split(separator: ".", omittingEmptySubsequences: false)
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")
    for label in labels {
        guard (1...63).contains(label.utf8.count), label.allSatisfy(allowed.contains),
              label.first != "-", label.last != "-" else { return nil }
    }
    return name
}

/// The entry of `domains` that `host` is, or is under; nil for an IP address or no match.
public func domain(containing host: String, in domains: [String]) -> String? {
    guard Network(host) == nil, let name = normalizedDomain(host) else { return nil }
    return domains.first { name == $0 || name.hasSuffix("." + $0) }
}

/// The domain names themselves when two lists share a domain, ignoring case.
public func sharedDomains(_ first: [String], _ second: [String]) -> [String] {
    Set(first.compactMap(normalizedDomain)).intersection(second.compactMap(normalizedDomain)).sorted()
}

/// A resolver file lapin wrote.
public struct ResolverFile: Equatable {
    public let domain: String
    public let profile: String
    public let interface: String
    public let nameservers: [String]

    public init(domain: String, profile: String, interface: String, nameservers: [String]) {
        self.domain = domain
        self.profile = profile
        self.interface = interface
        self.nameservers = nameservers
    }
}

public func resolverFileContents(profile: String, interface: String, nameservers: [String], excluded: Bool = false) -> String {
    var lines = [
        "\(resolverMarker)\(profile) \(interface)",
        excluded
            ? "# Excluded from split DNS: uses the Mac's DNS, not the VPN's."
            : "# Written by lapin while '\(profile)' is connected; removed when it disconnects.",
    ]
    lines += nameservers.map { "nameserver \($0)" }
    // Lower comes first; ahead of resolvers other VPN clients add for the same domain.
    lines.append("search_order 1")
    return lines.joined(separator: "\n") + "\n"
}

/// Nameserver addresses from `/etc/resolv.conf` (the Mac's default DNS, not per-domain VPN files).
public func systemNameservers(resolvConf: String = "/etc/resolv.conf") -> [String] {
    guard let text = try? String(contentsOfFile: resolvConf, encoding: .utf8) else { return [] }
    var servers: [String] = []
    for line in text.split(separator: "\n") {
        let parts = line.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, parts[0] == "nameserver" else { continue }
        let address = String(parts[1])
        if Network(address) != nil { servers.append(address) }
    }
    return servers
}

/// The file's owner and nameservers if lapin wrote it; nil for anyone else's file.
public func parseResolverFile(_ contents: String, domain: String) -> ResolverFile? {
    let lines = contents.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let first = lines.first, first.hasPrefix(resolverMarker) else { return nil }
    let owner = first.dropFirst(resolverMarker.count).split(separator: " ")
    guard owner.count == 2 else { return nil }
    let nameservers = lines.compactMap { line -> String? in
        let parts = line.split(separator: " ")
        return parts.count == 2 && parts[0] == "nameserver" ? String(parts[1]) : nil
    }
    return ResolverFile(domain: domain, profile: String(owner[0]), interface: String(owner[1]), nameservers: nameservers)
}

/// What `/etc/resolver/<domain>` holds: nothing, a lapin file, or someone else's.
public enum ResolverFileState: Equatable {
    case missing
    case lapin(ResolverFile)
    case foreign
}

public func resolverFileState(for domain: String, in directory: String = resolverDirectory) -> ResolverFileState {
    let path = (directory as NSString).appendingPathComponent(domain)
    guard let data = FileManager.default.contents(atPath: path) else {
        return FileManager.default.fileExists(atPath: path) ? .foreign : .missing
    }
    return parseResolverFile(String(decoding: data, as: UTF8.self), domain: domain).map { .lapin($0) } ?? .foreign
}

/// Every resolver file lapin wrote, for any profile.
public func lapinResolverFiles(in directory: String = resolverDirectory) -> [ResolverFile] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
    return names.sorted().compactMap { name in
        guard case .lapin(let file) = resolverFileState(for: name, in: directory) else { return nil }
        return file
    }
}

/// Writes the profile's resolver files. Files of other programs or other connected profiles stay;
/// each one skipped is reported in the returned messages.
private func writeOneResolverFile(
    domain: String,
    profile: String,
    interface: String,
    nameservers: [String],
    excluded: Bool,
    in directory: String,
    isConnected: (String) -> Bool
) -> String {
    let path = (directory as NSString).appendingPathComponent(domain)
    switch resolverFileState(for: domain, in: directory) {
    case .foreign:
        return "\(path) isn't lapin's; left as it is, so \(domain) \(excluded ? "keeps its current DNS" : "doesn't use the VPN's DNS")"
    case .lapin(let file) where file.profile != profile && isConnected(file.profile):
        return "\(domain) already resolves through connected profile '\(file.profile)'; left as it is"
    case .lapin, .missing:
        break
    }
    let contents = resolverFileContents(profile: profile, interface: interface, nameservers: nameservers, excluded: excluded)
    do {
        try Data(contents.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        _ = chmod(path, 0o644)
        if excluded {
            return "\(domain) keeps the Mac's DNS (\(nameservers.joined(separator: ", ")))"
        }
        return "\(domain) resolves through \(nameservers.joined(separator: ", "))"
    } catch {
        return "could not write \(path): \(error.localizedDescription)"
    }
}

public func writeResolverFiles(
    domains: [String],
    exclude: [String] = [],
    profile: String,
    interface: String,
    nameservers: [String],
    systemNameservers: [String],
    in directory: String = resolverDirectory,
    isConnected: (String) -> Bool = isConnected(named:)
) -> [String] {
    var messages: [String] = []
    let vpnDomains = domains.compactMap(normalizedDomain)
    let excludes = exclude.compactMap(normalizedDomain)
    if vpnDomains.isEmpty, excludes.isEmpty {
        return []
    }
    if !vpnDomains.isEmpty, nameservers.isEmpty {
        messages.append("the gateway sent no DNS servers, so \(vpnDomains.joined(separator: ", ")) resolve as before")
    }
    do {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    } catch {
        return ["could not create \(directory): \(error.localizedDescription)"]
    }
    if !vpnDomains.isEmpty, !nameservers.isEmpty {
        for domain in vpnDomains {
            messages.append(writeOneResolverFile(
                domain: domain, profile: profile, interface: interface, nameservers: nameservers, excluded: false,
                in: directory, isConnected: isConnected
            ))
        }
    }
    if !excludes.isEmpty, systemNameservers.isEmpty {
        messages.append("could not read the Mac's DNS servers; \(excludes.joined(separator: ", ")) still use the VPN's DNS")
        return messages
    }
    for domain in excludes {
        messages.append(writeOneResolverFile(
            domain: domain, profile: profile, interface: interface, nameservers: systemNameservers, excluded: true,
            in: directory, isConnected: isConnected
        ))
    }
    return messages
}

/// Removes the resolver files lapin wrote for the profile, whatever its `domains` are now.
/// Returns the domains removed.
@discardableResult
public func removeResolverFiles(profile: String, in directory: String = resolverDirectory) -> [String] {
    lapinResolverFiles(in: directory).filter { $0.profile == profile }.compactMap { file in
        let path = (directory as NSString).appendingPathComponent(file.domain)
        return unlink(path) == 0 ? file.domain : nil
    }
}

/// lapin resolver files whose profile isn't connected (left by a crash or `kill -9`).
public func staleResolverFiles(
    in directory: String = resolverDirectory,
    isConnected: (String) -> Bool = isConnected(named:)
) -> [ResolverFile] {
    lapinResolverFiles(in: directory).filter { !isConnected($0.profile) }
}

/// Removes stale resolver files in one `sudo` call. A file is only removed if its first line still
/// names the same profile and interface, so a profile that connected meanwhile keeps its file.
/// `asRoot` exists for tests. Returns the domains removed.
public func removeStaleResolverFiles(_ files: [ResolverFile], in directory: String = resolverDirectory, asRoot: Bool = true) throws -> [String] {
    guard !files.isEmpty else { return [] }
    let script = #"""
        status=0
        while [ $# -gt 0 ]; do
            if [ "$(head -n 1 "$1" 2>/dev/null)" = "$2" ]; then rm -f "$1" || status=1; fi
            shift 2
        done
        exit $status
        """#
    var command = ["/bin/sh", "-c", script, "sh"]
    for file in files {
        command += [(directory as NSString).appendingPathComponent(file.domain), "\(resolverMarker)\(file.profile) \(file.interface)"]
    }
    let pid = asRoot ? try spawn("/usr/bin/sudo", command) : try spawn(command[0], Array(command.dropFirst()), quiet: true)
    guard waitForExit(pid) == 0 else { throw LapinError("Could not remove every stale file in \(directory).") }
    return files.map(\.domain).filter { !FileManager.default.fileExists(atPath: (directory as NSString).appendingPathComponent($0)) }
}

/// `lapin __vpnc-script`: openconnect's connection script, run as root. Handles the resolver files
/// for openconnect's `reason`; the caller then runs vpn-slice. Returns lines for the log.
public func handleVpncScript(
    profile: String,
    domains: [String],
    exclude: [String] = [],
    environment: [String: String],
    directory: String = resolverDirectory,
    systemNameservers: [String] = systemNameservers(),
    isConnected: (String) -> Bool
) -> [String] {
    switch environment["reason"] {
    case "connect", "reconnect":
        let nameservers = ["INTERNAL_IP4_DNS", "INTERNAL_IP6_DNS"]
            .flatMap { (environment[$0] ?? "").split(separator: " ").map(String.init) }
        let interface = environment["TUNDEV"] ?? "unknown"
        return writeResolverFiles(
            domains: domains, exclude: exclude, profile: profile, interface: interface,
            nameservers: nameservers, systemNameservers: systemNameservers,
            in: directory, isConnected: isConnected
        )
    case "disconnect":
        let removed = removeResolverFiles(profile: profile, in: directory)
        return removed.isEmpty ? [] : ["removed DNS settings for \(removed.joined(separator: ", "))"]
    default:
        return []
    }
}
