import Foundation

public enum HookEvent: String {
    case connect, reconnect, disconnect
}

/// Variables a hook gets on top of lapin's own environment.
public func hookEnvironment(profile name: String, interface: String?, event: HookEvent) -> [String: String] {
    [
        "LAPIN_PROFILE": name,
        "LAPIN_INTERFACE": interface ?? "",
        "LAPIN_EVENT": event.rawValue,
    ]
}

public enum HookResult: Equatable {
    case succeeded
    case failed(exitStatus: Int32)
    case timedOut
    case couldNotStart(String)
}

/// Runs an `onConnect` / `onDisconnect` hook with `/bin/sh -c` as the current user (lapin never runs
/// as root), with stdin from /dev/null. A leading `~` is expanded. The hook and anything it started
/// are killed after `timeout` seconds.
public func runHook(_ command: String, environment: [String: String], timeout: TimeInterval = 30) -> HookResult {
    let devNull = open("/dev/null", O_RDONLY | O_CLOEXEC)
    defer { if devNull >= 0 { close(devNull) } }
    let pid: pid_t
    do {
        pid = try spawn(
            "/bin/sh", ["-c", expandingTilde(command)],
            standardInput: devNull >= 0 ? devNull : nil,
            environment: environment,
            newProcessGroup: true
        )
    } catch {
        return .couldNotStart("\(error)")
    }

    let deadline = Date().addingTimeInterval(timeout)
    var status: Int32 = 0
    while true {
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid { break }
        if result == -1, errno != EINTR { return .failed(exitStatus: 1) }
        if Date() >= deadline {
            kill(-pid, SIGTERM)
            usleep(2_000_000)
            kill(-pid, SIGKILL)
            _ = waitForExit(pid)
            return .timedOut
        }
        usleep(100_000)
    }
    let signal = status & 0x7f
    let exitStatus = signal == 0 ? (status >> 8) & 0xff : 128 + signal
    return exitStatus == 0 ? .succeeded : .failed(exitStatus: exitStatus)
}
