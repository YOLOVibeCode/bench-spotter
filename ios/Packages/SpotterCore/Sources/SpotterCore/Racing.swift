import Foundation
import Synchronization

/// Runs `work`, and gives `otherwise` instead when it takes longer than `seconds` on the given clock.
/// It does not wait for work that ignores being cancelled.
func firstResult<T: Sendable>(
    within seconds: TimeInterval, on clock: any SpotterClock, otherwise: T, _ work: @escaping @Sendable () async -> T
) async -> T {
    let once = Once<T>()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            once.arm(continuation)
            let worker = Task { once.fire(await work()) }
            let timer = Task {
                do { try await clock.sleep(seconds: seconds) } catch { return }
                once.fire(otherwise)
            }
            once.own([worker, timer])
        }
    } onCancel: {
        once.fire(otherwise)
    }
}

/// Hands exactly one value to one waiting task, whoever brings it first.
private final class Once<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, Never>?
        var fired = false
        var early: T?
        var tasks: [Task<Void, Never>] = []
    }

    private let state = Mutex(State())

    func arm(_ continuation: CheckedContinuation<T, Never>) {
        let early: T? = state.withLock { state in
            if state.fired { return state.early }
            state.continuation = continuation
            return nil
        }
        if let early { continuation.resume(returning: early) }
    }

    func own(_ tasks: [Task<Void, Never>]) {
        let tooLate = state.withLock { state in
            if state.fired { return true }
            state.tasks = tasks
            return false
        }
        if tooLate { tasks.forEach { $0.cancel() } }
    }

    func fire(_ value: T) {
        let (continuation, tasks): (CheckedContinuation<T, Never>?, [Task<Void, Never>]) = state.withLock { state in
            guard !state.fired else { return (nil, []) }
            state.fired = true
            let waiting = state.continuation
            state.continuation = nil
            if waiting == nil { state.early = value }
            let tasks = state.tasks
            state.tasks = []
            return (waiting, tasks)
        }
        tasks.forEach { $0.cancel() }
        continuation?.resume(returning: value)
    }
}
