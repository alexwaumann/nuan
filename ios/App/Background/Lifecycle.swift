import Foundation
import os
import TranslatePipeline
import TranslateStore

/// When to suspend and resume the shared database (GRDB `observesSuspensionNotifications`, which
/// avoids the 0xdead10cc kill for a lock held in the App Group container while suspended).
///
/// - Foreground: resumed.
/// - Background with no job running: suspended at once.
/// - Background with jobs running on background time: left open so they can write; suspended when
///   the last one ends or its time expires.
@MainActor
final class Lifecycle {
    private let activity: ContinuedProcessingActivity
    private(set) var inBackground = false
    private var suspended = false
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Between", category: "lifecycle")

    init(activity: ContinuedProcessingActivity) {
        self.activity = activity
    }

    func didBecomeActive() {
        inBackground = false
        if suspended {
            log.info("Database resumed")
            AppDatabase.resume()
            suspended = false
        }
    }

    func didEnterBackground() {
        inBackground = true
        let running = activity.activeCount
        if running > 0 { log.info("In background with \(running) running job(s); database stays open") }
        suspendIfIdle()
    }

    /// Called (on the main queue) when the last background job ended.
    func jobsBecameIdle() {
        suspendIfIdle()
    }

    private func suspendIfIdle() {
        guard inBackground, !suspended, activity.activeCount == 0 else { return }
        log.info("Database suspended (in background, no running jobs)")
        AppDatabase.suspend()
        suspended = true
    }
}
