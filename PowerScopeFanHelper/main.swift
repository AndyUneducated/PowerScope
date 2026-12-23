// PowerScope fan helper: a root LaunchDaemon that writes fan speeds over the SMC on behalf of
// PowerScope, and hands the fans back to macOS whenever `FanSafety` says so.
//
// Everything runs on the main dispatch queue (the main actor): the 1 Hz safety tick, XPC
// requests (dispatched onto the main queue in arrival order), sleep/wake notifications and SIGTERM.

import Foundation
import IOKit
import IOKit.pwr_mgt

guard geteuid() == 0 else {
    FileHandle.standardError.write(Data("local.powerscope.fanhelper must run as root (as a LaunchDaemon).\n".utf8))
    exit(1)
}

// A closed pipe must never kill the helper before it can restore automatic.
signal(SIGPIPE, SIG_IGN)

// MARK: - XPC

/// The exported object. Each request is handed to the main queue, where `FanEngine` lives.
/// `DispatchQueue.main.async` is FIFO, so requests run in the order they arrived (a heartbeat
/// never overtakes the `setManual` sent before it); `Task { @MainActor in }` does not promise that.
nonisolated final class FanHelperEndpoint: NSObject, FanHelperXPC {
    private func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
    }

    func setAutomatic(reply: @escaping @Sendable (String?) -> Void) {
        onMain { reply(FanEngine.shared.setAutomatic()) }
    }

    func setManual(percent: Double, seconds: Double, reply: @escaping @Sendable (String?) -> Void) {
        onMain { reply(FanEngine.shared.setManual(percent: percent, seconds: seconds)) }
    }

    func status(reply: @escaping @Sendable (Data) -> Void) {
        onMain { reply(FanEngine.shared.status().encoded()) }
    }

    func heartbeat() {
        onMain { FanEngine.shared.heartbeat() }
    }

    /// Registered in order like the rest (`startSelfTest` marks the test pending before this
    /// block returns, so a `setManual` queued behind it is refused); the test itself runs for
    /// ~30 s and answers when done.
    func selfTest(reply: @escaping @Sendable (String?) -> Void) {
        onMain {
            let run = FanEngine.shared.startSelfTest()
            Task { reply(await run.value) }
        }
    }
}

nonisolated final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard PeerValidator.isAllowed(connection) else { return false }
        connection.exportedInterface = NSXPCInterface(with: FanHelperXPC.self)
        connection.exportedObject = FanHelperEndpoint()
        connection.resume()
        return true
    }
}

// MARK: - Sleep and wake

private let kMessageCanSystemSleep: UInt32 = 0xE000_0270
private let kMessageSystemWillSleep: UInt32 = 0xE000_0280
private let kMessageSystemHasPoweredOn: UInt32 = 0xE000_0300
private let kMessageSystemWillPowerOn: UInt32 = 0xE000_0320

/// The root power domain connection, needed to acknowledge sleep.
nonisolated(unsafe) var rootPowerPort: io_connect_t = 0

/// Delivered on the main queue (see `IONotificationPortSetDispatchQueue` below).
private let powerCallback: IOServiceInterestCallback = { _, _, messageType, argument in
    MainActor.assumeIsolated {
        switch messageType {
        case kMessageCanSystemSleep:
            IOAllowPowerChange(rootPowerPort, Int(bitPattern: argument))
        case kMessageSystemWillSleep:
            FanEngine.shared.willSleep()
            IOAllowPowerChange(rootPowerPort, Int(bitPattern: argument))
        case kMessageSystemWillPowerOn, kMessageSystemHasPoweredOn:
            // Both mean the Mac is awake again; `didWake` is idempotent, and taking either one
            // keeps a single lost message from leaving `setManual` refused.
            FanEngine.shared.didWake()
        default:
            break
        }
    }
}

var powerNotifyPort: IONotificationPortRef?
var powerNotifier: io_object_t = 0
rootPowerPort = IORegisterForSystemPower(nil, &powerNotifyPort, powerCallback, &powerNotifier)
if rootPowerPort != 0, let powerNotifyPort {
    IONotificationPortSetDispatchQueue(powerNotifyPort, .main)
} else {
    fanHelperLog.error("IORegisterForSystemPower failed; sleep will not revert the fans until wake/heartbeat")
}

// MARK: - Termination

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN) // delivered to the dispatch source instead of killing the process
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    source.setEventHandler {
        MainActor.assumeIsolated {
            FanEngine.shared.terminate()
            exit(0)
        }
    }
    source.resume()
    signalSources.append(source)
}

// MARK: - Start

FanEngine.shared.start()

let tickTimer = DispatchSource.makeTimerSource(queue: .main)
tickTimer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
tickTimer.setEventHandler {
    MainActor.assumeIsolated { FanEngine.shared.tick() }
}
tickTimer.resume()

let listenerDelegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: FanHelperProtocol.machServiceName)
listener.delegate = listenerDelegate
listener.resume()

fanHelperLog.notice("fan helper \(FanHelperProtocol.version) started")
dispatchMain()
