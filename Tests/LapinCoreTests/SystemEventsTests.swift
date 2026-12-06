import Foundation
import Testing
import LapinCore

struct TunnelCheckHostTests {
    @Test func prefersKeepAliveHost() throws {
        let profile = try decodeProfile(#""keepAlive": {"host": "10.20.30.40"}"#)
        #expect(profile.tunnelCheckHost == "10.20.30.40")
    }

    @Test func fallsBackToFirstHost() throws {
        let json = #"""
        {"gateway": "h", "username": "u", "keychainService": "s", "keychainAccount": "a",
         "routes": ["10.0.0.0/8"], "hosts": ["jira.example.com", "git.example.com"]}
        """#
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        #expect(profile.tunnelCheckHost == "jira.example.com")
    }

    @Test func noCheckForRoutesOnly() throws {
        #expect(try decodeProfile().tunnelCheckHost == nil)
    }

    @Test func onByDefault() throws {
        #expect(try decodeProfile().resolvedReconnectOnNetworkChange)
        #expect(try !decodeProfile(#""reconnectOnNetworkChange": false"#).resolvedReconnectOnNetworkChange)
    }
}

struct SystemEventMonitorTests {
    @Test func startsAndStopsWithoutEvents() {
        var monitor: SystemEventMonitor? = SystemEventMonitor(queue: DispatchQueue(label: "test")) { _ in
            Issue.record("no event expected")
        }
        monitor?.start()
        usleep(200_000)
        monitor = nil
        #expect(monitor == nil)
    }
}
