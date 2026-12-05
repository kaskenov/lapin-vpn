import Foundation
import IOKit
import IOKit.pwr_mgt
import SystemConfiguration

public enum SystemEvent: Equatable {
    case wake
    case networkChange
}

// iokit_common_msg() values from IOKit/IOMessage.h; Swift doesn't import those macros.
private let messageCanSystemSleep: UInt32 = 0xE000_0270
private let messageSystemWillSleep: UInt32 = 0xE000_0280
private let messageSystemHasPoweredOn: UInt32 = 0xE000_0300

/// Reports wake from sleep and changes of the primary network (interface or router), on `queue`.
/// Works without a run loop, so it suits a CLI whose main thread is blocked in `waitpid`.
public final class SystemEventMonitor {
    private let queue: DispatchQueue
    private let handler: (SystemEvent) -> Void
    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var store: SCDynamicStore?
    private var lastNetwork: [String: String] = [:]

    public init(queue: DispatchQueue, handler: @escaping (SystemEvent) -> Void) {
        self.queue = queue
        self.handler = handler
    }

    public func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()

        rootPort = IORegisterForSystemPower(context, &notifyPort, { refcon, _, messageType, argument in
            guard let refcon else { return }
            Unmanaged<SystemEventMonitor>.fromOpaque(refcon).takeUnretainedValue().power(messageType, argument)
        }, &notifier)
        if rootPort != 0, let notifyPort {
            IONotificationPortSetDispatchQueue(notifyPort, queue)
        }

        var storeContext = SCDynamicStoreContext(version: 0, info: context, retain: nil, release: nil, copyDescription: nil)
        store = SCDynamicStoreCreate(nil, "lapin" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<SystemEventMonitor>.fromOpaque(info).takeUnretainedValue().networkChanged()
        }, &storeContext)
        if let store {
            let keys = Self.networkKeys as CFArray
            SCDynamicStoreSetNotificationKeys(store, keys, nil)
            lastNetwork = currentNetwork()
            SCDynamicStoreSetDispatchQueue(store, queue)
        }
    }

    deinit {
        if let store { SCDynamicStoreSetDispatchQueue(store, nil) }
        if notifier != 0 { IODeregisterForSystemPower(&notifier) }
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        if rootPort != 0 { IOServiceClose(rootPort) }
    }

    private static let networkKeys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]

    private func power(_ messageType: UInt32, _ argument: UnsafeMutableRawPointer?) {
        switch messageType {
        case messageCanSystemSleep, messageSystemWillSleep:
            // Without an answer macOS waits 30 seconds before sleeping.
            IOAllowPowerChange(rootPort, Int(bitPattern: argument))
        case messageSystemHasPoweredOn:
            handler(.wake)
        default:
            break
        }
    }

    private func networkChanged() {
        let network = currentNetwork()
        guard network != lastNetwork else { return }
        lastNetwork = network
        handler(.networkChange)
    }

    /// Primary interface and router per address family. Other keys (service IDs) change without
    /// the network actually changing.
    private func currentNetwork() -> [String: String] {
        guard let store else { return [:] }
        var summary: [String: String] = [:]
        for key in Self.networkKeys {
            guard let value = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] else { continue }
            for field in ["PrimaryInterface", "Router"] {
                if let text = value[field] as? String { summary["\(key) \(field)"] = text }
            }
        }
        return summary
    }
}

/// Whether one ping to `host` gets an answer within `timeoutSeconds`.
public func pingSucceeds(_ host: String, timeoutSeconds: Int = 2) -> Bool {
    guard let pid = try? spawn("/sbin/ping", ["-c", "1", "-t", String(timeoutSeconds), "-q", host], quiet: true) else {
        return false
    }
    return waitForExit(pid) == 0
}
