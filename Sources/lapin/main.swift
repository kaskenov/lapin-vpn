import Foundation
import LapinCore

func printUsage() {
    print("""
    Usage:
      lapin [profile]               Connect (same as 'lapin connect')
      lapin connect [profile]       Connect using ~/.config/lapin/<profile>.json; Ctrl+C disconnects
      lapin up [profile] [-d]       Same as connect; -d keeps the VPN running in the background
                                    once it's up, so the terminal can be closed
      lapin down [profile|--all]    Disconnect a connection (background or not) and wait for it
      lapin logs [profile] [-f]     Show a background connection's log; -f follows it
      lapin otp [profile] [--stdin] Send the one-time code a background connection waits for
      lapin create [profile]        Create a profile from a template and open it in $EDITOR (nano if unset)
      lapin edit [profile]          Open an existing profile in $EDITOR
      lapin create|edit [profile] --from-json <file|->
                                    Write the whole profile from JSON (- reads stdin) after
                                    checking it, without an editor
      lapin set <profile> <key> <value…>
                                    Set one key: 'lapin set work routes 10.0.0.0/8 172.16.5.0/24',
                                    'lapin set work keepAlive.host 10.0.0.1'
      lapin unset <profile> <key>   Remove a key, so its default applies
      lapin password [profile] [--stdin]
                                    Save the profile's VPN password in the keychain;
                                    --stdin reads it from the first line of stdin
      lapin show [profile] [--json] Print the profile with defaults filled in (never the password)
      lapin copy <from> <to>        Copy a profile and its saved password
      lapin rename <from> <to>      Rename a profile and move its saved password
      lapin list [--json]           Show all profiles and whether a password is saved
      lapin status [profile] [--verify] [--json]
                                    Show tunnel interface, uptime, routes, and hosts of connected
                                    profiles; --verify fails unless everything goes through the
                                    tunnel
      lapin status [profile] --watch [--json]
                                    Print connection events as they happen (connecting,
                                    connected, lost, reconnecting, gave up, disconnected)
      lapin doctor [--json]         Check dependencies, profiles, and common misconfiguration
      lapin cleanup [-y]            Remove /etc/hosts entries left behind by crashed tunnels
      lapin remove <profile> [-y]   Delete the profile and its saved password
      lapin help, -h, --help        Show this help
      lapin --version, -v           Show the version

    [profile] defaults to "default". Profiles live in ~/.config/lapin/.
    Run lapin without sudo; it calls sudo for openconnect itself.

    For scripts and front-ends: --json prints machine-readable output (errors too), and
    --non-interactive (implied when stdin isn't a terminal) fails with exit code 3 instead of
    asking. Formats and exit codes: docs/cli-interface.md.

    Getting started:
      lapin create work             # fill in host, username, routes, hosts
      lapin password work           # or skip this: lapin asks when it connects
      lapin work
    """)
}

func run() -> Int32 {
    var arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.contains("--non-interactive") {
        isInteractive = false
        arguments.removeAll { $0 == "--non-interactive" }
    }
    // With --json, errors are printed as JSON on stdout too, so a program reads one format.
    let json = arguments.contains("--json")

    // Background mode's own processes (see Background.swift), and openconnect's script for split DNS.
    switch arguments.first {
    case "__daemon":
        return arguments.count == 2 ? runDaemon(named: arguments[1]) : ExitCode.usage
    case "__helper":
        return runHelperLauncher(Array(arguments.dropFirst()))
    case "__helper-run":
        return runHelperProcess(Array(arguments.dropFirst()))
    case "__vpnc-script":
        return runVpncScript(Array(arguments.dropFirst()))
    default:
        break
    }

    // Under sudo the login keychain isn't reachable, so refuse early with a clear message.
    if getuid() == 0 {
        fputs("lapin: run without sudo; it will ask for your password when starting openconnect.\n", stderr)
        return ExitCode.failure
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
        case "connect", "up":
            let parsed = try parseArguments(commandArguments, flags: ["--json", "-d", "--detach"])
            let name = try parsed.singleProfile() ?? "default"
            let profile = try loadProfilePrintingWarnings(named: name)
            if parsed.has("-d") || parsed.has("--detach") {
                return try startInBackground(profile, named: name, json: json)
            }
            return try connect(profile, named: name)
        case "down":
            let parsed = try parseArguments(commandArguments, flags: ["--all", "--json"])
            if parsed.has("--all"), !parsed.profiles.isEmpty {
                throw LapinError("Give a profile or --all, not both.", kind: .usage)
            }
            return try disconnect(named: parsed.singleProfile(), all: parsed.has("--all"))
        case "logs":
            let parsed = try parseArguments(commandArguments, flags: ["-f", "--follow"])
            return try showLogs(named: parsed.singleProfile() ?? "default", follow: parsed.has("-f") || parsed.has("--follow"))
        case "otp":
            let parsed = try parseArguments(commandArguments, flags: ["--stdin", "--json"])
            return try sendCode(named: parsed.singleProfile() ?? "default", fromStandardInput: parsed.has("--stdin"))
        case "create", "edit":
            var rest = commandArguments
            let source = try takeOption("--from-json", from: &rest)
            let name = try parseArguments(rest, flags: ["--json"]).singleProfile() ?? "default"
            if let source {
                return try writeProfileFromJSON(named: name, source: source, creating: arguments[0] == "create")
            }
            return arguments[0] == "create" ? try createProfile(named: name) : try editProfile(named: name)
        case "set", "unset":
            // Values are taken as they are: openconnectArguments start with "-".
            return try setProfileKey(commandArguments, unset: arguments[0] == "unset")
        case "password":
            let parsed = try parseArguments(commandArguments, flags: ["--stdin"])
            return try savePassword(named: parsed.singleProfile() ?? "default", fromStandardInput: parsed.has("--stdin"))
        case "show":
            let parsed = try parseArguments(commandArguments, flags: ["--json"])
            let name = try parsed.singleProfile() ?? "default"
            let profile = ResolvedProfile(try loadProfilePrintingWarnings(named: name))
            print(json ? try prettyJSON(ShowReport(name: name, profile: profile)) : try profile.json())
            return 0
        case "copy", "rename":
            let command = arguments[0]
            let profiles = try parseArguments(commandArguments).profiles
            guard profiles.count == 2 else {
                throw LapinError("Usage: 'lapin \(command) <from> <to>'.", kind: .usage)
            }
            return try copyOrRename(from: profiles[0], to: profiles[1], rename: command == "rename")
        case "status":
            let parsed = try parseArguments(commandArguments, flags: ["--verify", "--json", "--watch"])
            if parsed.has("--watch") {
                guard !parsed.has("--verify") else { throw LapinError("--watch and --verify can't be combined.", kind: .usage) }
                return try watchStatus(named: parsed.singleProfile(), json: json)
            }
            return try showStatus(named: parsed.singleProfile(), verify: parsed.has("--verify"), json: json)
        case "cleanup":
            let parsed = try parseArguments(commandArguments, flags: ["-y", "--yes"])
            guard parsed.profiles.isEmpty else { throw LapinError("'cleanup' takes no profile.", kind: .usage) }
            return try cleanup(skipQuestion: parsed.has("-y") || parsed.has("--yes"))
        case "list":
            let parsed = try parseArguments(commandArguments, flags: ["--json"])
            guard parsed.profiles.isEmpty else { throw LapinError("'list' takes no profile.", kind: .usage) }
            return try listProfiles(json: json)
        case "doctor":
            let parsed = try parseArguments(commandArguments, flags: ["--json"])
            guard parsed.profiles.isEmpty else { throw LapinError("'doctor' takes no profile.", kind: .usage) }
            return try runDoctor(json: json)
        case "remove":
            let parsed = try parseArguments(commandArguments, flags: ["-y", "--yes"])
            // No default here: removing should always name its target explicitly.
            guard let name = try parsed.singleProfile() else {
                throw LapinError("Specify the profile to remove: 'lapin remove <profile>'.", kind: .usage)
            }
            return try removeProfile(named: name, skipQuestion: parsed.has("-y") || parsed.has("--yes"))
        default:
            // `lapin`, `lapin <profile>` or `lapin --config=<profile>`: shorthand for connect.
            let parsed = try parseArguments(arguments, flags: ["--json", "-d", "--detach"])
            let name = try parsed.singleProfile() ?? "default"
            let profile = try loadProfilePrintingWarnings(named: name)
            if parsed.has("-d") || parsed.has("--detach") {
                return try startInBackground(profile, named: name, json: json)
            }
            return try connect(profile, named: name)
        }
    } catch {
        if json, let output = try? prettyJSON(ErrorReport(error)) {
            print(output)
        } else {
            fputs("lapin: \(error)\n", stderr)
        }
        return (error as? LapinError)?.exitCode ?? ExitCode.failure
    }
}

exit(run())
