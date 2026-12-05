import Foundation

public struct LapinError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public let configDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/lapin", isDirectory: true)

/// Subcommand names; reserved so `lapin <profile>` can never be mistaken for a command.
public let commandNames: Set<String> = ["connect", "create", "edit", "password", "list", "remove", "doctor", "help"]

public let defaultOpenconnectPath = "/opt/homebrew/bin/openconnect"
public let defaultVpnSlicePath = "/opt/homebrew/bin/vpn-slice"
public let defaultBundledHipReportPath = "/opt/homebrew/opt/openconnect/libexec/openconnect/hipreport.sh"
