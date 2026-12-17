import Foundation

/// When the Dashboard may automatically pull a connection's new transactions.
///
/// Every launch and every return to the foreground used to pull EVERY connection, and each pull imports
/// on the main thread and writes into the same store the Dashboard is watching — so every return to the
/// app caused a burst of redraws even when nothing could have changed in the last few seconds. A
/// connection that was synced within `minimumInterval` is simply skipped; anything older, and any
/// connection that has never synced, is pulled exactly as before. Manual refresh buttons never go
/// through this and are unaffected.
enum PlaidPullThrottle {
    /// How fresh a sync must be for the automatic pull to skip it.
    static let minimumInterval: TimeInterval = 120

    static func shouldPull(lastSyncedAt: Date?, now: Date = .now) -> Bool {
        guard let lastSyncedAt else { return true }
        let elapsed = now.timeIntervalSince(lastSyncedAt)
        // A timestamp in the future (clock change) is never trusted to suppress a pull.
        return elapsed < 0 || elapsed >= minimumInterval
    }
}
