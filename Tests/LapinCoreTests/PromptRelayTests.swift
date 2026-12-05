import Foundation
import Testing
import LapinCore

/// Runs `script` with its stderr going through `relayPrompts`; returns the prompts seen, the relayed
/// stderr, and the script's stdout.
private func relay(_ script: String, answer: @escaping (String) -> String?) throws -> (prompts: [String], stderr: String, stdout: String) {
    func makePipe() -> (read: Int32, write: Int32) {
        var ends: [Int32] = [0, 0]
        precondition(pipe(&ends) == 0)
        return (ends[0], ends[1])
    }
    let input = makePipe(), errors = makePipe(), relayed = makePipe(), output = makePipe()
    let pid = try spawn("/bin/sh", ["-c", script], standardInput: input.read, standardOutput: output.write, standardError: errors.write)
    [input.read, errors.write, output.write].forEach { close($0) }

    var prompts: [String] = []
    relayPrompts(from: errors.read, to: relayed.write, input: input.write, idle: 0.2) { prompt in
        prompts.append(prompt)
        return answer(prompt)
    }
    _ = waitForExit(pid)
    [errors.read, relayed.write].forEach { close($0) }

    func readAll(_ descriptor: Int32) -> String {
        defer { close(descriptor) }
        return String(decoding: FileHandle(fileDescriptor: descriptor).readDataToEndOfFile(), as: UTF8.self)
    }
    return (prompts, readAll(relayed.read), readAll(output.read))
}

struct PromptRelayTests {
    @Test func answersPromptAfterItAppears() throws {
        let result = try relay(#"""
        printf 'POST https://vpn.example.com/\nChallenge: ' >&2
        read code
        echo "got $code"
        echo 'Connected as 10.0.0.2' >&2
        """#) { _ in "123456" }
        #expect(result.prompts == ["Challenge: "])
        #expect(result.stdout == "got 123456\n")
        #expect(result.stderr == "POST https://vpn.example.com/\nConnected as 10.0.0.2\n")
    }

    @Test func linesWithoutPromptPassThrough() throws {
        let result = try relay("printf 'one\\ntwo\\n' >&2; printf 'no newline at the end' >&2") { _ in
            Issue.record("output that ends without pausing isn't a prompt")
            return nil
        }
        #expect(result.stderr == "one\ntwo\nno newline at the end")
    }

    @Test func nilAnswerClosesInput() throws {
        let result = try relay(#"printf 'Code: ' >&2; if read code; then echo "got $code"; else echo eof; fi"#) { _ in nil }
        #expect(result.stdout == "eof\n")
    }

    @Test func promptLabel() {
        #expect(oneTimeCodePrompt(for: "work", openconnectPrompt: "Challenge: ") == "One-time code for work (Challenge): ")
        #expect(oneTimeCodePrompt(for: "work", openconnectPrompt: " : ") == "One-time code for work: ")
    }
}

struct MFAProfileTests {
    @Test func promptIsTheOnlyMode() throws {
        #expect(try decodeProfile(#""mfa": "prompt""#).promptsForCode)
        #expect(try !decodeProfile().promptsForCode)
        try withSavedProfile(#""mfa": "push""#) { name in
            #expect(throws: LapinError.self) { try loadProfile(named: name) }
        }
    }
}
