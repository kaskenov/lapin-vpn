import Foundation

/// lapin's exit codes, documented in docs/cli-interface.md. Programs may rely on them.
public enum ExitCode {
    public static let ok: Int32 = 0
    public static let failure: Int32 = 1
    public static let usage: Int32 = 2
    /// lapin needed a password, code, or confirmation and wasn't allowed to ask.
    public static let needsInput: Int32 = 3
    public static let notConnected: Int32 = 4
}

public struct LapinError: Error, CustomStringConvertible {
    public enum Kind: Equatable {
        case failure
        case usage
        /// What's missing: `password`, `otp`, or `confirmation`.
        case needsInput(String)
        case notConnected
    }

    public let description: String
    public let kind: Kind

    public init(_ description: String, kind: Kind = .failure) {
        self.description = description
        self.kind = kind
    }

    public var exitCode: Int32 {
        switch kind {
        case .failure: return ExitCode.failure
        case .usage: return ExitCode.usage
        case .needsInput: return ExitCode.needsInput
        case .notConnected: return ExitCode.notConnected
        }
    }
}

/// What lapin prints on stdout instead of the error message when called with `--json`.
public struct ErrorReport: Encodable {
    public let schemaVersion = 1
    public let error: Details

    public struct Details: Encodable {
        /// `error`, `usage`, `needs_input`, or `not_connected`.
        public let code: String
        public let message: String
        /// With `needs_input`: `password`, `otp`, or `confirmation`; otherwise null.
        public let input: String?

        private enum CodingKeys: String, CodingKey { case code, message, input }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(code, forKey: .code)
            try container.encode(message, forKey: .message)
            try container.encode(input, forKey: .input)
        }
    }

    public init(_ error: Error) {
        let lapinError = error as? LapinError ?? LapinError("\(error)")
        let code: String
        var input: String?
        switch lapinError.kind {
        case .failure: code = "error"
        case .usage: code = "usage"
        case .needsInput(let what):
            code = "needs_input"
            input = what
        case .notConnected: code = "not_connected"
        }
        self.error = Details(code: code, message: lapinError.description, input: input)
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, error }
}

public let configDirectory = lapinConfigDirectory(home: FileManager.default.homeDirectoryForCurrentUser)

/// lapin's config directory in the given home directory.
public func lapinConfigDirectory(home: URL) -> URL {
    home.appendingPathComponent(".config/lapin", isDirectory: true)
}

/// Subcommand names; reserved so `lapin <profile>` can never be mistaken for a command.
public let commandNames: Set<String> = [
    "connect", "create", "edit", "password", "list", "remove", "doctor", "help",
    "show", "copy", "rename", "status", "cleanup", "set", "unset", "up", "down", "logs", "otp", "__vpnc-script",
    "__daemon", "__helper", "__helper-run",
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
