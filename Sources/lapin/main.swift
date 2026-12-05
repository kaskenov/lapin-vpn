import Foundation
import LapinCore

func printUsage() {
    print("""
    Usage:
      lapin [profile]               Connect (same as 'lapin connect')
      lapin connect [profile]       Connect using ~/.config/lapin/<profile>.json; Ctrl+C disconnects
      lapin create [profile]        Create a profile from a template and open it in $EDITOR (nano if unset)
      lapin edit [profile]          Open an existing profile in $EDITOR
      lapin password [profile] [--stdin]
                                    Save the profile's VPN password in the keychain;
                                    --stdin reads it from the first line of stdin
      lapin show [profile]          Print the profile with defaults filled in (never the password)
      lapin copy <from> <to>        Copy a profile and its saved password
      lapin rename <from> <to>      Rename a profile and move its saved password
      lapin list                    Show all profiles and whether a password is saved
      lapin status [profile] [--verify] [--json]
                                    Show tunnel interface, uptime, routes, and hosts of connected
                                    profiles; --verify fails unless everything goes through the
                                    tunnel; --json prints machine-readable output
      lapin doctor                  Check dependencies, profiles, and common misconfiguration
      lapin cleanup [-y]            Remove /etc/hosts entries left behind by crashed tunnels
      lapin remove <profile>        Delete the profile and its saved password
      lapin help, -h, --help        Show this help
      lapin --version, -v           Show the version

    [profile] defaults to "default". Profiles live in ~/.config/lapin/.
    Run lapin without sudo; it calls sudo for openconnect itself.

    Getting started:
      lapin create work             # fill in host, username, routes, hosts
      lapin password work           # or skip this: lapin asks when it connects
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
            print("lapin \(LapinVersion.current)")
            return 0
        case "connect":
            let name = try profileArgument(from: commandArguments) ?? "default"
            return try connect(loadProfilePrintingWarnings(named: name), named: name)
        case "create":
            return try createProfile(named: profileArgument(from: commandArguments) ?? "default")
        case "edit":
            return try editProfile(named: profileArgument(from: commandArguments) ?? "default")
        case "password":
            let parsed = try parseArguments(commandArguments, flags: ["--stdin"])
            return try savePassword(named: parsed.singleProfile() ?? "default", fromStandardInput: parsed.has("--stdin"))
        case "show":
            let profile = try loadProfilePrintingWarnings(named: profileArgument(from: commandArguments) ?? "default")
            print(try ResolvedProfile(profile).json())
            return 0
        case "copy", "rename":
            let command = arguments[0]
            let profiles = try parseArguments(commandArguments).profiles
            guard profiles.count == 2 else {
                throw LapinError("Usage: 'lapin \(command) <from> <to>'.")
            }
            return try copyOrRename(from: profiles[0], to: profiles[1], rename: command == "rename")
        case "status":
            let parsed = try parseArguments(commandArguments, flags: ["--verify", "--json"])
            return try showStatus(named: parsed.singleProfile(), verify: parsed.has("--verify"), json: parsed.has("--json"))
        case "cleanup":
            let parsed = try parseArguments(commandArguments, flags: ["-y", "--yes"])
            guard parsed.profiles.isEmpty else { throw LapinError("'cleanup' takes no profile.") }
            return try cleanup(skipQuestion: parsed.has("-y") || parsed.has("--yes"))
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
            return try connect(loadProfilePrintingWarnings(named: name), named: name)
        }
    } catch {
        fputs("lapin: \(error)\n", stderr)
        return 1
    }
}

exit(run())