import Foundation

struct LapinError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

let configDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/lapin", isDirectory: true)

/// Subcommand names; reserved so `lapin <profile>` can never be mistaken for a command.
let commandNames: Set<String> = ["connect", "create", "edit", "password", "list", "remove", "doctor", "help"]

let defaultOpenconnectPath = "/opt/homebrew/bin/openconnect"
let defaultVpnSlicePath = "/opt/homebrew/bin/vpn-slice"
let defaultBundledHipReportPath = "/opt/homebrew/opt/openconnect/libexec/openconnect/hipreport.sh"