import Foundation

/// Fixed-window counters in memory (per server process).
public actor RateLimiter {
    private struct Window {
        var start: Date
        var count: Int
    }

    private var windows: [String: Window] = [:]
    private var lastPrune = Date.distantPast

    public init() {}

    /// Counts one event for `key`. Returns nil when allowed, else the seconds until the window resets.
    public func hit(_ key: String, limit: Int, per window: TimeInterval, now: Date) -> Int? {
        prune(now: now)
        var w = windows[key] ?? Window(start: now, count: 0)
        if now.timeIntervalSince(w.start) >= window { w = Window(start: now, count: 0) }
        guard w.count < limit else {
            return max(1, Int((window - now.timeIntervalSince(w.start)).rounded(.up)))
        }
        w.count += 1
        windows[key] = w
        return nil
    }

    private func prune(now: Date) {
        guard now.timeIntervalSince(lastPrune) > 600 else { return }
        lastPrune = now
        // Windows are at most a day long.
        windows = windows.filter { now.timeIntervalSince($0.value.start) < 86_400 }
    }
}
