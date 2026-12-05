import Testing
import LapinCore

struct ShellQuoteTests {
    @Test func wrapsPlainPath() {
        #expect(shellQuote("/opt/homebrew/bin/vpn-slice") == "'/opt/homebrew/bin/vpn-slice'")
    }

    @Test func escapesEmbeddedSingleQuote() {
        #expect(shellQuote("it's") == "'it'\\''s'")
    }
}