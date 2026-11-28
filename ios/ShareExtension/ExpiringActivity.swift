import Foundation

/// Asks the system for a little time to finish short work (cancelling jobs, suspending the
/// database) when the extension may be suspended. If the time runs out the work is cancelled.
nonisolated enum ExpiringActivity {
    /// Starts `work` under an expiring activity without waiting for it.
    static func run(_ reason: String, _ work: @escaping @Sendable () async -> Void) {
        _ = start(reason, work)
    }

    /// Runs `work` under an expiring activity and waits for it.
    static func protect(_ reason: String, _ work: @escaping @Sendable () async -> Void) async {
        await start(reason, work).value
    }

    private static func start(_ reason: String, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let done = DispatchSemaphore(value: 0)
        let task = Task {
            await work()
            done.signal()
        }
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
            if expired {
                task.cancel()
            } else {
                // Keeps the activity (and the process) alive until the work is done.
                _ = done.wait(timeout: .now() + 20)
            }
        }
        return task
    }
}
