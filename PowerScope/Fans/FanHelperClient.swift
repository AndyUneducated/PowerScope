import Foundation

/// What `FanController` needs from the root helper. The real one wraps `NSXPCConnection`;
/// tests use a fake. Calls throw when the helper cannot be reached; a returned string is the
/// helper's own refusal.
protocol FanHelperClient: AnyObject {
    /// Called on the main actor when an open connection is interrupted or invalidated
    /// (not when `reset()` drops it).
    var onDisconnect: (() -> Void)? { get set }
    func setAutomatic() async throws -> String?
    func setManual(percent: Double, seconds: Double) async throws -> String?
    func status() async throws -> FanHelperStatus
    func heartbeat()
    func selfTest() async throws -> String?
    /// Drops the connection; the next call opens a new one.
    func reset()
}

enum FanHelperClientError: LocalizedError {
    case unavailable, timedOut

    var errorDescription: String? {
        switch self {
        case .unavailable: "The fan helper is not running."
        case .timedOut: "The fan helper did not answer."
        }
    }
}

/// Resumes a continuation exactly once: from the reply, the XPC error handler or the timeout,
/// whichever comes first.
nonisolated private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }
}

/// The helper over XPC (`local.powerscope.fanhelper` in the system domain).
final class XPCFanHelperClient: FanHelperClient {
    var onDisconnect: (() -> Void)?
    private var connection: NSXPCConnection?
    /// Counts the connections opened. A dropped connection is told apart from its replacement
    /// by this number, not by its address, which a freed connection can share with a new one.
    private var serial = 0
    private let machServiceName: String

    init(machServiceName: String = FanHelperProtocol.machServiceName) {
        self.machServiceName = machServiceName
    }

    static let requestTimeout: TimeInterval = 5
    /// The self-test can take ~40 s (two methods × 12 s, the wait after `Ftst`, plus settling).
    static let selfTestTimeout: TimeInterval = 120

    private func current() -> NSXPCConnection {
        if let connection { return connection }
        let c = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: FanHelperXPC.self)
        serial += 1
        let id = serial
        let dropped: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.dropped(id) }
        }
        c.interruptionHandler = dropped
        c.invalidationHandler = dropped
        c.resume()
        connection = c
        return c
    }

    private func dropped(_ id: Int) {
        // A connection we already let go of (`reset`) is not news.
        guard let connection, serial == id else { return }
        self.connection = nil
        connection.invalidate()
        onDisconnect?()
    }

    func reset() {
        let c = connection
        connection = nil
        c?.invalidate()
    }

    private func call<T: Sendable>(timeout: TimeInterval,
                                   _ send: (FanHelperXPC, @escaping @Sendable (Result<T, Error>) -> Void) -> Void) async throws -> T {
        let c = current()
        return try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            // XPC calls the error handler on its own queue. Without `@Sendable` the closure is
            // taken as main-actor code and the app traps when the helper refuses or is missing.
            let proxy = c.remoteObjectProxyWithErrorHandler { @Sendable error in once.resume(.failure(error)) }
            guard let helper = proxy as? FanHelperXPC else {
                once.resume(.failure(FanHelperClientError.unavailable))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                once.resume(.failure(FanHelperClientError.timedOut))
            }
            send(helper) { once.resume($0) }
        }
    }

    func setAutomatic() async throws -> String? {
        try await call(timeout: Self.requestTimeout) { helper, done in
            helper.setAutomatic { done(.success($0)) }
        }
    }

    func setManual(percent: Double, seconds: Double) async throws -> String? {
        try await call(timeout: Self.requestTimeout) { helper, done in
            helper.setManual(percent: percent, seconds: seconds) { done(.success($0)) }
        }
    }

    func status() async throws -> FanHelperStatus {
        try await call(timeout: Self.requestTimeout) { helper, done in
            helper.status { data in done(Result { try FanHelperStatus.decode(data) }) }
        }
    }

    func heartbeat() {
        (current().remoteObjectProxyWithErrorHandler { @Sendable _ in } as? FanHelperXPC)?.heartbeat()
    }

    func selfTest() async throws -> String? {
        try await call(timeout: Self.selfTestTimeout) { helper, done in
            helper.selfTest { done(.success($0)) }
        }
    }
}
