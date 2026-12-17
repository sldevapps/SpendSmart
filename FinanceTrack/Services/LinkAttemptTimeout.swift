import Foundation

/// PLAID LINK FREEZE FIX — thrown when STARTING a Plaid Link attempt (requesting the link token)
/// does not finish within the startup limit.
struct LinkAttemptTimedOut: Error, LocalizedError {
    var errorDescription: String? { "The bank connection took too long to start. Please try again." }
}

/// A startup deadline for a Link attempt. Races the real work against a timer and returns
/// whichever finishes FIRST.
///
/// Unlike a plain `withThrowingTaskGroup` race, this does not wait for the losing side to finish:
/// a task group does not return until every child has completed, so if the work ever ignored
/// cancellation (a stuck auth refresh, a request that never resolves) the deadline would not
/// actually release the caller. Here the first finisher resumes the caller exactly once, via a
/// lock-protected gate, and the loser is merely cancelled (cooperatively) and its late result
/// discarded. One call = one operation; there is no retry loop anywhere in this type.
enum LinkAttemptTimeout {
    /// The proven startup limit from the original September freeze fix.
    static let startupSeconds: Double = 20

    static func run<T: Sendable>(
        seconds: Double = startupSeconds,
        onTimerArmed: (@Sendable () -> Void)? = nil,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let gate = Gate<T>(continuation)
            onTimerArmed?()
            gate.work = Task {
                do { gate.finish(.success(try await operation())) }
                catch { gate.finish(.failure(error)) }
            }
            gate.timer = Task {
                do { try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000)) }
                catch { return } // cancelled because the work finished first
                gate.finish(.failure(LinkAttemptTimedOut()))
            }
        }
    }

    /// Resumes the continuation at most once and cancels whichever side lost.
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var _work: Task<Void, Never>?
        private var _timer: Task<Void, Never>?

        init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

        var work: Task<Void, Never>? {
            get { lock.lock(); defer { lock.unlock() }; return _work }
            set { lock.lock(); _work = newValue; lock.unlock() }
        }
        var timer: Task<Void, Never>? {
            get { lock.lock(); defer { lock.unlock() }; return _timer }
            set { lock.lock(); _timer = newValue; lock.unlock() }
        }

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            let work = _work, timer = _timer
            lock.unlock()
            guard let pending else { return } // the other side already won
            pending.resume(with: result)
            work?.cancel()
            timer?.cancel()
        }
    }
}
