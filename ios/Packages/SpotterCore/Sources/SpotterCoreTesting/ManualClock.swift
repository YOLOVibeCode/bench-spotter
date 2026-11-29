import Foundation
import SpotterCore
import Synchronization

/// A clock that only moves when a test moves it. `sleep` returns when `advance` has carried the time past
/// its end.
public final class ManualClock: SpotterClock {
    private struct Sleeper {
        var id: Int
        var wakeAt: TimeInterval
        var continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: TimeInterval
        var nextID = 0
        var sleepers: [Sleeper] = []
        var cancelled: Set<Int> = []
    }

    private let state: Mutex<State>

    public init(now: TimeInterval = 1000) {
        state = Mutex(State(now: now))
    }

    public func now() -> TimeInterval {
        state.withLock { $0.now }
    }

    /// Moves the time forward and wakes every sleeper whose time has come.
    public func advance(by seconds: TimeInterval) {
        let due: [Sleeper] = state.withLock { state in
            state.now += max(0, seconds)
            let due = state.sleepers.filter { $0.wakeAt <= state.now }
            state.sleepers.removeAll { $0.wakeAt <= state.now }
            return due
        }
        for sleeper in due.sorted(by: { $0.wakeAt < $1.wakeAt }) { sleeper.continuation.resume() }
    }

    /// How many tasks are asleep on this clock.
    public var sleepers: Int {
        state.withLock { $0.sleepers.count }
    }

    public func sleep(seconds: TimeInterval) async throws {
        let id = state.withLock { state in
            state.nextID += 1
            return state.nextID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Outcome { case wait, wake, cancel }
                let outcome: Outcome = state.withLock { state in
                    if state.cancelled.remove(id) != nil { return .cancel }
                    if seconds <= 0 { return .wake }
                    state.sleepers.append(Sleeper(id: id, wakeAt: state.now + seconds, continuation: continuation))
                    return .wait
                }
                switch outcome {
                case .wait: break
                case .wake: continuation.resume()
                case .cancel: continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let sleeper: Sleeper? = state.withLock { state in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else {
                    state.cancelled.insert(id)  // not asleep yet: remember, so it never falls asleep
                    return nil
                }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }
}
