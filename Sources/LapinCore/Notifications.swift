import Foundation

/// Posts a macOS notification through osascript. Never blocks and never fails: errors are ignored.
public func postNotification(title: String, message: String) {
    // Passing the texts as arguments keeps them out of the AppleScript source, so no quoting is needed.
    let arguments = [
        "-e", "on run argv",
        "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
        "-e", "end run",
        title, message,
    ]
    guard let pid = try? spawn("/usr/bin/osascript", arguments, standardInput: nil, quiet: true) else { return }
    DispatchQueue.global().async { _ = waitForExit(pid) }
}
