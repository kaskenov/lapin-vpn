import Foundation
import Testing
import LapinCore

struct HookTests {
    @Test func environmentNamesProfileInterfaceAndEvent() {
        #expect(hookEnvironment(profile: "work", interface: "utun4", event: .reconnect) == [
            "LAPIN_PROFILE": "work", "LAPIN_INTERFACE": "utun4", "LAPIN_EVENT": "reconnect",
        ])
        #expect(hookEnvironment(profile: "work", interface: nil, event: .disconnect)["LAPIN_INTERFACE"] == "")
    }

    @Test func hookSeesEnvironmentAndRunsAsUser() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("lapin-hook-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        let environment = hookEnvironment(profile: "work", interface: "utun4", event: .connect)
        let command = #"printf '%s %s %s %s' "$LAPIN_PROFILE" "$LAPIN_INTERFACE" "$LAPIN_EVENT" "$(id -u)" > "#
            + shellQuote(output.path)
        #expect(runHook(command, environment: environment) == .succeeded)
        #expect(try String(contentsOf: output, encoding: .utf8) == "work utun4 connect \(getuid())")
    }

    @Test func reportsExitStatus() {
        #expect(runHook("exit 3", environment: [:]) == .failed(exitStatus: 3))
    }

    @Test func expandsLeadingTildeOnly() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(expandingTilde("~/bin/work-up.sh --mount") == "\(home)/bin/work-up.sh --mount")
        #expect(expandingTilde("~") == home)
        #expect(expandingTilde("echo ~/x") == "echo ~/x")
    }

    @Test func slowHookIsStoppedWithItsChildren() {
        let started = Date()
        #expect(runHook("sleep 30 & sleep 30", environment: [:], timeout: 0.5) == .timedOut)
        #expect(Date().timeIntervalSince(started) < 10)
    }
}
