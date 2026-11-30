import Foundation

/// Runs jobs in the background of this process, keeps the per-device and global concurrency limits,
/// and wakes long-polling requests when a job finishes. Job inputs live only inside the running
/// task's closure, in memory.
public actor JobRunner {
    public enum Reservation: Equatable, Sendable {
        case ok
        case deviceBusy
        case serverBusy
    }

    private var reservedByDevice: [UUID: Int] = [:]
    private var reservedTotal = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var waiters: [UUID: [UUID: CheckedContinuation<Void, Never>]] = [:]
    private var shuttingDown = false

    public init() {}

    /// Holds one slot for `device` if it has fewer than `perDevice` and the server fewer than
    /// `total` jobs. Pair with `launch` or `release`.
    public func reserve(device: UUID, perDevice: Int, total: Int) -> Reservation {
        if shuttingDown || reservedTotal >= total { return .serverBusy }
        if reservedByDevice[device, default: 0] >= perDevice { return .deviceBusy }
        reservedByDevice[device, default: 0] += 1
        reservedTotal += 1
        return .ok
    }

    /// Gives back a slot that was not used.
    public func release(device: UUID) {
        let n = reservedByDevice[device, default: 0] - 1
        reservedByDevice[device] = n > 0 ? n : nil
        reservedTotal = max(0, reservedTotal - 1)
    }

    /// Starts `work` for a reserved slot. The slot is released and waiters woken when it ends.
    public func launch(job: UUID, device: UUID, _ work: @escaping @Sendable () async -> Void) {
        tasks[job] = Task {
            await work()
            self.finished(job: job, device: device)
        }
    }

    private func finished(job: UUID, device: UUID) {
        tasks[job] = nil
        release(device: device)
        for (_, c) in waiters.removeValue(forKey: job) ?? [:] { c.resume() }
    }

    public func isRunning(_ job: UUID) -> Bool { tasks[job] != nil }

    public var runningCount: Int { tasks.count }

    /// Returns when the job finishes or after `timeout`, whichever comes first (immediately when
    /// it is not running here).
    public func wait(for job: UUID, timeout: Duration) async {
        guard tasks[job] != nil, timeout > .zero else { return }
        let token = UUID()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.suspend(job, token) }
            group.addTask { try? await Task.sleep(for: timeout) }
            await group.next()
            group.cancelAll()
            self.wake(job, token)
        }
    }

    private func suspend(_ job: UUID, _ token: UUID) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            if tasks[job] == nil {
                c.resume()
            } else {
                waiters[job, default: [:]][token] = c
            }
        }
    }

    private func wake(_ job: UUID, _ token: UUID) {
        waiters[job]?.removeValue(forKey: token)?.resume()
        if waiters[job]?.isEmpty == true { waiters[job] = nil }
    }

    /// Waits until every running job has finished (for tests and orderly shutdown).
    public func drain() async {
        while let (_, task) = tasks.first {
            await task.value
        }
    }

    /// Refuses new jobs, cancels the running ones and waits for them. Cancelled jobs stay "running"
    /// in the database and are marked lost at the next start.
    public func shutdown() async {
        shuttingDown = true
        for task in tasks.values { task.cancel() }
        await drain()
    }
}
