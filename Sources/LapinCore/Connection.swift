import Foundation

/// A connected profile holds an exclusive flock on this file. The kernel releases it when
/// lapin exits for any reason, so a crash never leaves a profile stuck as "connected".
public func lockURL(named name: String, in directory: URL = configDirectory) -> URL {
    directory.appendingPathComponent(".\(name).lock")
}

/// Returns the locked file descriptor; keep it open for as long as the connection runs.
public func acquireConnectionLock(named name: String) throws -> Int32 {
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

public func isConnected(named name: String) -> Bool {
    isConnected(named: name, in: configDirectory)
}

/// `directory` is another user's config directory, for root processes started through sudo.
public func isConnected(named name: String, in directory: URL) -> Bool {
    let descriptor = open(lockURL(named: name, in: directory).path, O_RDONLY | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    // Closing the descriptor drops the shared lock again if we got it.
    defer { close(descriptor) }
    return flock(descriptor, LOCK_SH | LOCK_NB) != 0
}

/// Routes, hosts or logins the profile shares with profiles that are already connected.
public func conflicts(with profile: Profile, named name: String) -> [String] {
    var messages: [String] = []
    for otherName in profileNames() where otherName != name && isConnected(named: otherName) {
        guard let other = try? loadProfile(named: otherName) else { continue }

        if other.gateway.caseInsensitiveCompare(profile.gateway) == .orderedSame && other.username == profile.username {
            messages.append("'\(otherName)' is connected to the same gateway as the same user; the gateway may disconnect it.")
        }
        for route in profile.routes {
            guard let network = Network(route) else { continue }
            for otherRoute in other.routes where Network(otherRoute).map(network.overlaps) == true {
                messages.append("route \(route) overlaps \(otherRoute) from connected profile '\(otherName)'; traffic in the overlap goes through whichever tunnel connected last.")
            }
        }
        if profile.resolvedSplitMode == .exclude || other.resolvedSplitMode == .exclude {
            messages.append("'\(otherName)' is already connected; exclude mode installs a default route through the VPN and will take over other traffic.")
        }
        let sharedHosts = Set(profile.hosts.map { $0.lowercased() }).intersection(other.hosts.map { $0.lowercased() })
        for host in sharedHosts.sorted() {
            messages.append("host \(host) is also in connected profile '\(otherName)'; /etc/hosts will use whichever entry comes first.")
        }
        for domain in sharedDomains(profile.resolvedVpnDnsDomains, other.resolvedVpnDnsDomains) {
            messages.append("domain \(domain) is also in connected profile '\(otherName)'; it keeps resolving through that VPN's DNS.")
        }
    }
    for domain in profile.resolvedVpnDnsDomains + profile.resolvedMacDnsDomains where resolverFileState(for: domain) == .foreign {
        messages.append("\(resolverDirectory)/\(domain) wasn't written by lapin and stays as it is.")
    }
    return messages
}

/// vpn-slice argv for the profile's active split mode. `resolve` looks up exclude hosts/domains
/// with the Mac's DNS so their addresses can be passed as `%ip` bypasses.
public func vpnSliceArguments(
    for profile: Profile,
    resolve: (String) -> [String] = resolveHostAddresses
) -> [String] {
    switch profile.resolvedSplitMode {
    case .include:
        return [profile.resolvedVpnSlicePath] + profile.routes + profile.hosts
    case .exclude:
        var arguments = [
            profile.resolvedVpnSlicePath,
            "--route-internal",
            "--route-splits",
            "--no-host-names",
            "0.0.0.0/0",
            "::/0",
        ]
        for route in profile.resolvedExcludeRoutes {
            arguments.append("%\(route)")
        }
        for host in profile.resolvedExcludeHosts {
            if Network(host) != nil {
                arguments.append("%\(host)")
            } else {
                for address in resolve(host) {
                    arguments.append("%\(address)")
                }
            }
        }
        for domain in profile.resolvedExcludeDomains {
            for address in resolve(domain) {
                arguments.append("%\(address)")
            }
        }
        return arguments
    }
}

/// The `openconnect` command line (without `sudo`) for the profile. The CLI and any future
/// privileged helper must both build it here so they can't drift apart.
/// With VPN or Mac DNS domains, openconnect runs vpn-slice through `lapin __vpnc-script`
/// (at `lapinPath`), which writes the resolver files as root first.
public func openconnectArguments(
    for profile: Profile,
    named name: String,
    hipReport: String?,
    user: String,
    lapinPath: String,
    resolve: (String) -> [String] = resolveHostAddresses
) -> [String] {
    var command = vpnSliceArguments(for: profile, resolve: resolve)
    let vpnDomains = profile.resolvedVpnDnsDomains
    let macDomains = profile.resolvedMacDnsDomains
    if !vpnDomains.isEmpty || !macDomains.isEmpty {
        var script = [lapinPath, "__vpnc-script", name] + vpnDomains
        if !macDomains.isEmpty {
            script += ["--exclude"] + macDomains
        }
        command = script + ["--"] + command
    }
    let script = command.map(shellQuote).joined(separator: " ")

    var arguments = [
        profile.resolvedOpenconnectPath,
        "--protocol=\(profile.resolvedProtocol)",
        "-u", profile.username,
        "--passwd-on-stdin",
        "-s", script,
    ]
    if let hipReport {
        // openconnect runs as root; the report script doesn't need to.
        arguments += ["--csd-wrapper=\(hipReport)", "--csd-user=\(user)"]
    }
    if let certificate = profile.resolvedCertificate {
        arguments.append("--certificate=\(certificate)")
    }
    if let key = profile.resolvedCertificateKey {
        arguments.append("--sslkey=\(key)")
    }
    arguments += profile.openconnectArguments ?? []
    arguments.append(profile.gateway)
    return arguments
}
