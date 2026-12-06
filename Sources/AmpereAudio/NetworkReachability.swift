import Foundation
import Network

/// Wraps `NWPathMonitor` so the radio controller can await network restoration after a drop.
public actor NetworkReachability {
    public static let shared = NetworkReachability()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "\(bundleID).reachability")
    private var isSatisfied = true
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var started = false

    public init() {}

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task {
                await self?.updateStatus(satisfied: satisfied)
            }
        }
        monitor.start(queue: queue)
    }

    private func updateStatus(satisfied: Bool) {
        isSatisfied = satisfied
        if satisfied {
            let pending = waiters.values
            waiters.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }
    }

    /// Suspends until the network path is `.satisfied` (or returns immediately if already online).
    public func waitUntilSatisfied() async {
        startIfNeeded()
        if isSatisfied { return }

        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if isSatisfied {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let continuation = waiters.removeValue(forKey: id) {
            continuation.resume()
        }
    }
}
