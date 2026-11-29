import CoreVideo
import Foundation
import Synchronization

/// Hands every value to everyone who is listening at that moment. A listener that joins later does not get
/// what was sent before.
final class Broadcast<Value: Sendable>: Sendable {
    private let listeners = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])

    /// A new stream of what is sent from now on. It ends when `finish()` is called.
    func stream(keeping policy: AsyncStream<Value>.Continuation.BufferingPolicy = .unbounded) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: policy)
        let id = UUID()
        listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.listeners.withLock { $0[id] = nil }
        }
        return stream
    }

    func send(_ value: Value) {
        let all = listeners.withLock { Array($0.values) }
        for listener in all { listener.yield(value) }
    }

    /// Ends every stream handed out so far.
    func finish() {
        let all = listeners.withLock { listeners in
            let all = Array(listeners.values)
            listeners = [:]
            return all
        }
        for listener in all { listener.finish() }
    }

    var listenerCount: Int {
        listeners.withLock { $0.count }
    }
}

/// Looks at a condition every 20 milliseconds until it holds. Returns false when the time runs out, or when
/// the task was cancelled.
///
/// The kit's publishers announce changes only, and never what the state already is. So "wait until" is done by
/// looking at the state itself.
@discardableResult
func waitUntil(seconds: TimeInterval, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .milliseconds(Int(max(0, seconds) * 1000))
    while true {
        if await condition() { return true }
        if ContinuousClock.now >= deadline || Task.isCancelled { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

/// A decoded picture. `CVPixelBuffer` is not `Sendable`; this one is never written to after it was made.
struct DecodedPixels: @unchecked Sendable {
    let buffer: CVPixelBuffer
    var width: Int { CVPixelBufferGetWidth(buffer) }
    var height: Int { CVPixelBufferGetHeight(buffer) }
}

/// Holds one value that may be set from another thread.
final class Slot<Value: Sendable>: Sendable {
    private let held = Mutex<Value?>(nil)

    func put(_ value: Value?) {
        held.withLock { $0 = value }
    }

    var value: Value? {
        held.withLock { $0 }
    }

    /// Hands the value out and empties the slot.
    func take() -> Value? {
        held.withLock { held in
            let value = held
            held = nil
            return value
        }
    }
}

/// Hands one waiting task its answer, from whoever brings one first. Later answers are dropped.
final class FirstAnswer<Value: Sendable>: Sendable {
    private let waiting: Mutex<CheckedContinuation<Value, Never>?>

    init(_ continuation: CheckedContinuation<Value, Never>) {
        waiting = Mutex(continuation)
    }

    func give(_ value: Value) {
        let continuation = waiting.withLock { waiting in
            let continuation = waiting
            waiting = nil
            return continuation
        }
        continuation?.resume(returning: value)
    }
}
