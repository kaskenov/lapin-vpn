import Foundation
import LapinCore

/// `lapin __vpnc-script <profile> <domain>… -- <vpn-slice command…>`: openconnect's connection
/// script for profiles with `domains`, run as root. Writes or removes the resolver files, then
/// becomes vpn-slice, which handles routes and hosts as usual.
func runVpncScript(_ arguments: [String]) -> Int32 {
    guard let separator = arguments.firstIndex(of: "--"), separator >= 1, separator + 1 < arguments.count else {
        fputs("lapin: usage: lapin __vpnc-script <profile> <domain>… -- <command…>\n", stderr)
        return ExitCode.usage
    }
    let profile = arguments[0]
    let domains = Array(arguments[1..<separator])
    let command = Array(arguments[(separator + 1)...])
    let environment = ProcessInfo.processInfo.environment

    if (try? profileURL(named: profile)) != nil {
        // Root's home isn't the user's: connected profiles are found through the user sudo ran for.
        let userConfig = environment["SUDO_USER"]
            .flatMap { FileManager.default.homeDirectory(forUser: $0) }
            .map { lapinConfigDirectory(home: $0) } ?? configDirectory
        let lines = handleVpncScript(
            profile: profile, domains: domains, environment: environment,
            isConnected: { isConnected(named: $0, in: userConfig) }
        )
        for line in lines { fputs("lapin: \(line)\n", stderr) }
    }

    let argv = command.map { strdup($0) } + [nil]
    execv(command[0], argv)
    fputs("lapin: could not run \(command[0]): \(String(cString: strerror(errno)))\n", stderr)
    return ExitCode.failure
}
