import Foundation

// Source layout: Config, Profile, Commands, Keychain, Doctor, Connect, ProcessSpawn, Version — one executable target.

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
            print("lapin \(LapinVersion.current)")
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