import Foundation
import SpotterCore
import Synchronization

/// A brain that says what a test tells it to. No network.
///
/// It records "brain:start", "brain:end", "ask:<kind>:<text>|picture=yes|detail=short" and, when an answer was
/// cancelled by the app, "ask:closed".
public final class FakeBrain: BrainClient {
    /// One answer to one `/ask`.
    public struct Reply: Sendable {
        public var events: [BrainEvent]
        /// When set, the stream fails with this error after its events, as a broken connection does.
        public var failure: (any Error)?
        /// The stream stays open after its events until `release()` is called, like an answer still being written.
        public var holdOpen: Bool

        public init(_ events: [BrainEvent], failure: (any Error)? = nil, holdOpen: Bool = false) {
            self.events = events
            self.failure = failure
            self.holdOpen = holdOpen
        }

        /// A plain answer: the state, the text in pieces, `done`.
        public static func answer(_ text: String..., walk: WalkState = .none) -> Reply {
            Reply([.meta(walk)] + text.map(BrainEvent.text) + [.done(BrainDone())])
        }

        /// The link fails before anything arrives.
        public static func unreachable() -> Reply {
            Reply([], failure: URLError(.cannotConnectToHost))
        }

        /// The brain reports an error.
        public static func error(_ code: String, say: String = "") -> Reply {
            Reply([.error(BrainErrorEvent(code: code, say: say))])
        }
    }

    private struct State {
        var replies: [Reply] = []
        var fallback: (@Sendable (AskRequest) -> Reply)?
        var asks: [AskRequest] = []
        var starts: [WalkPlace?] = []
        var ends = 0
        var startFailure: (any Error)?
        var gates: [Gate] = []
        var released = false
    }

    private let recorder: EventRecorder
    private let state = Mutex(State())

    /// - Parameter fallback: makes the answer when the list of replies has run out. Without one, the brain
    ///   answers "Fake answer."
    public init(recorder: EventRecorder = EventRecorder(), replies: [Reply] = [], fallback: (@Sendable (AskRequest) -> Reply)? = nil) {
        self.recorder = recorder
        state.withLock { state in
            state.replies = replies
            state.fallback = fallback
        }
    }

    /// Adds answers, used in order, one for each `/ask`.
    public func enqueue(_ replies: Reply...) {
        state.withLock { $0.replies += replies }
    }

    /// Makes `/start` fail with this error. `nil` makes it work again.
    public func failStart(with error: (any Error)?) {
        state.withLock { $0.startFailure = error }
    }

    /// Lets every answer that was held open come to its end.
    public func release() {
        let gates: [Gate] = state.withLock { state in
            state.released = true
            let gates = state.gates
            state.gates = []
            return gates
        }
        for gate in gates { gate.open() }
    }

    /// Every `/ask` so far.
    public var asks: [AskRequest] { state.withLock { $0.asks } }
    /// The `resume` of every `/start` so far.
    public var starts: [WalkPlace?] { state.withLock { $0.starts } }
    public var ends: Int { state.withLock { $0.ends } }

    public func start(session: String, resume: WalkPlace?) async throws -> BrainStart {
        recorder.add("brain:start")
        let failure = state.withLock { state in
            state.starts.append(resume)
            return state.startFailure
        }
        if let failure { throw failure }
        return BrainStart(brain: "fake", model: "fake")
    }

    public func end(session: String) async throws {
        recorder.add("brain:end")
        state.withLock { $0.ends += 1 }
    }

    public func health() async throws -> BrainHealth {
        BrainHealth(version: "0", brain: "fake", model: "fake", signedIn: true)
    }

    public func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> {
        let reply: Reply = state.withLock { state in
            state.asks.append(request)
            let reply = state.replies.isEmpty ? (state.fallback?(request) ?? .answer("Fake answer.")) : state.replies.removeFirst()
            if reply.holdOpen { state.released = false }
            return reply
        }
        recorder.add(Self.line(for: request))
        let recorder = self.recorder
        return AsyncThrowingStream { continuation in
            let task = Task {
                for event in reply.events {
                    await Task.yield()
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                if reply.holdOpen, !Task.isCancelled { await self.hold() }
                if Task.isCancelled {
                    recorder.add("ask:closed")
                    continuation.finish(throwing: CancellationError())
                } else if let failure = reply.failure {
                    continuation.finish(throwing: failure)
                } else {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// How an `/ask` is written in the record: "ask:command:next:next|picture=yes|detail=short".
    public static func line(for request: AskRequest) -> String {
        let command = request.command.map { ":\($0.rawValue)" } ?? ""
        let picture = request.image == nil ? "no" : "yes"
        return "ask:\(request.kind.rawValue)\(command):\(request.text)|picture=\(picture)|detail=\(request.detail.rawValue)"
    }

    /// Waits for `release()`, or for the reader to go away.
    private func hold() async {
        let gate = Gate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.arm(continuation)
                let open: Bool = state.withLock { state in
                    if state.released { return true }
                    state.gates.append(gate)
                    return false
                }
                if open { gate.open() }
            }
        } onCancel: {
            gate.open()
        }
    }
}

/// A continuation that may be resumed from two sides, once.
private final class Gate: Sendable {
    private let state = Mutex<(continuation: CheckedContinuation<Void, Never>?, opened: Bool)>((nil, false))

    func arm(_ continuation: CheckedContinuation<Void, Never>) {
        let already = state.withLock { state in
            if state.opened { return true }
            state.continuation = continuation
            return false
        }
        if already { continuation.resume() }
    }

    func open() {
        let waiting: CheckedContinuation<Void, Never>? = state.withLock { state in
            state.opened = true
            let waiting = state.continuation
            state.continuation = nil
            return waiting
        }
        waiting?.resume()
    }
}
