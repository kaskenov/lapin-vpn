import Foundation

public struct LapinError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public let configDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/lapin", isDirectory: true)

/// Subcommand names; reserved so `lapin <profile>` can never be mistaken for a command.
public let commandNames: Set<String> = [
    "connect", "create", "edit", "password", "list", "remove", "doctor", "help",
    "show", "copy", "rename", "status", "cleanup",
]

/// Where Homebrew lives, and how lapin found out.
public struct HomebrewPrefix: Equatable {
    public enum Source: Equatable {
        case environment, standardLocation, brewCommand, fallback
    }

    public let path: String
    public let source: Source

    public init(path: String, source: Source) {
        self.path = path
        self.source = source
    }

    /// `$HOMEBREW_PREFIX`, else the first standard prefix (Apple Silicon, then Intel) with `bin/brew`,
    /// else `brew --prefix`. `brewPrefix` runs last because starting brew takes a while.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:),
        brewPrefix: () -> String? = { runCapturing("/usr/bin/env", ["brew", "--prefix"]) }
    ) -> HomebrewPrefix {
        if let path = environment["HOMEBREW_PREFIX"], !path.isEmpty {
            return HomebrewPrefix(path: trimmingTrailingSlash(path), source: .environment)
        }
        for path in ["/opt/homebrew", "/usr/local"] where isExecutable(path + "/bin/brew") {
            return HomebrewPrefix(path: path, source: .standardLocation)
        }
        if let path = brewPrefix()?.trimmingCharacters(in: .whitespacesAndNewlines), path.hasPrefix("/") {
            return HomebrewPrefix(path: trimmingTrailingSlash(path), source: .brewCommand)
        }
        return HomebrewPrefix(path: "/opt/homebrew", source: .fallback)
    }

    private static func trimmingTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    public var openconnectPath: String { path + "/bin/openconnect" }
    public var vpnSlicePath: String { path + "/bin/vpn-slice" }
    public var hipReportPath: String { path + "/opt/openconnect/libexec/openconnect/hipreport.sh" }
}

/// Resolved once per run, on first use.
public let homebrewPrefix = HomebrewPrefix.resolve()

public var defaultOpenconnectPath: String { homebrewPrefix.openconnectPath }
public var defaultVpnSlicePath: String { homebrewPrefix.vpnSlicePath }
public var defaultBundledHipReportPath: String { homebrewPrefix.hipReportPath }
