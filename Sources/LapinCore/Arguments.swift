import Foundation

/// A command's arguments after the command name: profile names and the flags it accepts.
public struct ParsedArguments: Equatable {
    public var profiles: [String] = []
    public var flags: Set<String> = []

    public init(profiles: [String] = [], flags: Set<String> = []) {
        self.profiles = profiles
        self.flags = flags
    }

    /// The one profile given, or nil if none was.
    public func singleProfile() throws -> String? {
        guard profiles.count <= 1 else { throw LapinError("Only one profile can be given. See 'lapin help'.", kind: .usage) }
        return profiles.first
    }

    public func has(_ flag: String) -> Bool { flags.contains(flag) }
}

/// Parses positional `<name>`s, the undocumented `--config=<name>` / `--config <name>` / `-c <name>`
/// for scripts, and the given flags. Anything else starting with `-` is an error.
public func parseArguments(_ arguments: [String], flags allowedFlags: Set<String> = []) throws -> ParsedArguments {
    var parsed = ParsedArguments()
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument.hasPrefix("--config=") {
            parsed.profiles.append(String(argument.dropFirst("--config=".count)))
        } else if argument == "--config" || argument == "-c" {
            index += 1
            guard index < arguments.count else { throw LapinError("\(argument) requires a profile name.", kind: .usage) }
            parsed.profiles.append(arguments[index])
        } else if allowedFlags.contains(argument) {
            parsed.flags.insert(argument)
        } else if argument.hasPrefix("-") {
            throw LapinError("Unknown option '\(argument)'. See 'lapin help'.", kind: .usage)
        } else {
            parsed.profiles.append(argument)
        }
        index += 1
    }
    return parsed
}

/// Removes `option <value>` or `option=<value>` from the arguments and returns the value.
public func takeOption(_ option: String, from arguments: inout [String]) throws -> String? {
    if let index = arguments.firstIndex(where: { $0.hasPrefix(option + "=") }) {
        return String(arguments.remove(at: index).dropFirst(option.count + 1))
    }
    guard let index = arguments.firstIndex(of: option) else { return nil }
    guard index + 1 < arguments.count else { throw LapinError("\(option) requires a value.", kind: .usage) }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}

/// The profile argument of a command that takes at most one profile and no flags.
public func profileArgument(from arguments: [String]) throws -> String? {
    try parseArguments(arguments).singleProfile()
}
