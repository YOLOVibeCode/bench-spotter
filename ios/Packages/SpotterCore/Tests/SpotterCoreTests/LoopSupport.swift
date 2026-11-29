import Foundation
import SpotterCoreTesting
import Synchronization
import Testing
@testable import SpotterCore

/// A door that tasks wait at until a test opens it.
final class Door: Sendable {
    private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open = state.withLock { state in
                if state.open { return true }
                state.waiting.append(continuation)
                return false
            }
            if open { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            state.open = true
            let waiting = state.waiting
            state.waiting = []
            return waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

/// A brain whose answers a test writes by hand, one event at a time, and whose start and end a test can
/// hold back or make fail. No network.
///
/// It records "brain:start-begins", then "brain:start" or "brain:start-fails"; an "ask:..." line as `FakeBrain`
/// does; "brain:end-begins", then "brain:end" or "brain:end-fails".
final class HandBrain: BrainClient {
    private struct State {
        var asks: [AskRequest] = []
        var answers: [AsyncThrowingStream<BrainEvent, any Error>.Continuation] = []
        var ends = 0
    }

    let recorder: EventRecorder
    /// `/start` waits here. Open by default.
    let startDoor = Door()
    private let startFailure: (any Error)?
    private let endSeconds: Double
    private let endFailure: (any Error)?
    private let state = Mutex(State())

    init(
        recorder: EventRecorder = EventRecorder(), holdStart: Bool = false, startFailure: (any Error)? = nil,
        endSeconds: Double = 0, endFailure: (any Error)? = nil
    ) {
        self.recorder = recorder
        self.startFailure = startFailure
        self.endSeconds = endSeconds
        self.endFailure = endFailure
        if !holdStart { startDoor.open() }
    }

    var asks: [AskRequest] { state.withLock { $0.asks } }
    var ends: Int { state.withLock { $0.ends } }

    /// The answer to the newest `/ask` goes on with these events.
    func send(_ events: BrainEvent...) {
        let answer = state.withLock { $0.answers.last }
        for event in events { answer?.yield(event) }
    }

    /// The newest answer's stream ends: cleanly, or with a failure.
    func close(throwing failure: (any Error)? = nil) {
        let answer = state.withLock { $0.answers.last }
        if let failure { answer?.finish(throwing: failure) } else { answer?.finish() }
    }

    func start(session: String, resume: WalkPlace?) async throws -> BrainStart {
        recorder.add("brain:start-begins")
        await startDoor.pass()
        if let startFailure {
            recorder.add("brain:start-fails")
            throw startFailure
        }
        recorder.add("brain:start")
        return BrainStart(brain: "hand", model: "fake")
    }

    func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: BrainEvent.self)
        state.withLock { state in
            state.asks.append(request)
            state.answers.append(continuation)
        }
        recorder.add(FakeBrain.line(for: request))
        return stream
    }

    func end(session: String) async throws {
        recorder.add("brain:end-begins")
        state.withLock { $0.ends += 1 }
        if endSeconds > 0 { try? await Task.sleep(for: .milliseconds(Int(endSeconds * 1000))) }
        if let endFailure {
            recorder.add("brain:end-fails")
            throw endFailure
        }
        recorder.add("brain:end")
    }

    func health() async throws -> BrainHealth {
        BrainHealth(version: "0", brain: "hand", model: "fake", signedIn: true)
    }
}

/// Tones that can be made to take their time: the next one with this name returns only when the test opens
/// its door. Records "tone:<name>" when the tone begins.
final class SlowTones: TonePlaying {
    private let recorder: EventRecorder
    private let waiting = Mutex<(tone: Tone, door: Door)?>(nil)

    init(recorder: EventRecorder) {
        self.recorder = recorder
    }

    /// The next tone of this kind waits at the door that is handed back.
    func holdNext(_ tone: Tone) -> Door {
        let door = Door()
        waiting.withLock { $0 = (tone, door) }
        return door
    }

    func play(_ tone: Tone) async {
        recorder.add("tone:\(tone.rawValue)")
        let door: Door? = waiting.withLock { waiting in
            guard let now = waiting, now.tone == tone else { return nil }
            waiting = nil
            return now.door
        }
        await door?.pass()
    }
}

/// A recogniser that takes its time to start, and does not look at whether its task was cancelled meanwhile.
/// It records "hearing:start-begins", "hearing:started" and "hearing:stop".
final class SlowSource: TranscriptSource {
    private let recorder: EventRecorder
    private let seconds: Double
    private let state = Mutex<(running: Bool, text: AsyncStream<HeardText>.Continuation?)>((false, nil))

    init(recorder: EventRecorder, startSeconds: Double) {
        self.recorder = recorder
        seconds = startSeconds
    }

    /// True while it listens.
    var isRunning: Bool { state.withLock { $0.running } }

    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        recorder.add("hearing:start-begins")
        // A sleep that ignores cancellation, as a recogniser that is loading its model does.
        await Task.detached { try? await Task.sleep(for: .milliseconds(Int(self.seconds * 1000))) }.value
        let (stream, continuation) = AsyncStream.makeStream(of: HeardText.self)
        state.withLock { $0 = (true, continuation) }
        recorder.add("hearing:started")
        return stream
    }

    func stop() async {
        recorder.add("hearing:stop")
        let text = state.withLock { state in
            let text = state.text
            state = (false, nil)
            return text
        }
        text?.finish()
    }

    /// The recogniser gives up: its stream ends, and nobody asked for that.
    func giveUp() {
        let text = state.withLock { state in
            let text = state.text
            state = (false, nil)
            return text
        }
        text?.finish()
    }
}

/// The real clock, counting how often something went to sleep on it.
final class CountingClock: SpotterClock {
    private let clock = SystemClock()
    private let count = Mutex(0)

    var sleeps: Int { count.withLock { $0 } }

    func now() -> TimeInterval { clock.now() }

    func sleep(seconds: TimeInterval) async throws {
        count.withLock { $0 += 1 }
        try await clock.sleep(seconds: seconds)
    }
}

extension Array where Element == String {
    /// The lines of a record that are an `/ask`.
    var askLines: [String] { filter { $0.hasPrefix("ask:") && $0 != "ask:closed" } }
    /// The sentences that were given to the voice.
    var spokenLines: [String] { filter { $0.hasPrefix("say:") }.map { String($0.dropFirst(4)) } }
}
