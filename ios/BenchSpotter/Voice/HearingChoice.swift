import Foundation
import SpotterCore
import Synchronization

/// Tries several recognisers in order and listens with the first one that starts. This is how "the new
/// recogniser, else the older one" is done: each of them refuses cleanly on a phone where it cannot work.
actor FirstThatStarts: TranscriptSource {
    struct Choice: Sendable {
        var name: String
        var source: any TranscriptSource
    }

    private let choices: [Choice]
    private var active: Choice?
    /// How often `stop` was called. A start looks at it to see whether a stop came while it was waiting.
    private var stops = 0
    /// Why each one that was tried before did not start.
    private(set) var refusals: [String] = []

    init(_ choices: [Choice]) {
        self.choices = choices
    }

    /// The names of all of them, in the order they are tried.
    nonisolated var names: [String] { choices.map(\.name) }

    /// The one that is listening. `nil` before `start` and when none started.
    var chosen: String? { active?.name }

    /// Starts the first one that can. A `stop()` that arrives while one of them is still starting is not
    /// lost: that one is stopped as soon as it has started, the rest are not tried, and this throws
    /// `CancellationError`.
    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        await stop()
        let asked = stops
        refusals = []
        for choice in choices {
            let stream: AsyncStream<HeardText>
            do {
                stream = try await choice.source.start(vocabulary: vocabulary)
            } catch {
                guard stops == asked else { throw CancellationError() }
                refusals.append("\(choice.name): \(error)")
                continue
            }
            guard stops == asked else {
                await choice.source.stop()
                throw CancellationError()
            }
            active = choice
            return stream
        }
        throw HearingProblem.noneStarted(refusals)
    }

    func audioLevels() async -> AsyncStream<AudioLevel>? {
        await active?.source.audioLevels()
    }

    func stop() async {
        stops += 1
        let stopping = active
        active = nil
        await stopping?.source.stop()
    }
}

/// Counts what a recogniser sends, for the Session and First run screens.
///
/// The counts hold no words. The newest pieces of text are kept too, in memory only, for the one screen that
/// shows how the recogniser writes the key word; they are dropped when the session ends.
final class HearingMeter: Sendable {
    struct Line: Sendable, Equatable, Identifiable {
        var id: Int
        var text: String
        var isFinal: Bool
        var time: TimeInterval
        /// For a finished piece: how long after its last changing version it came.
        var secondsAfterLastChange: TimeInterval?
    }

    struct Facts: Sendable, Equatable {
        /// Pieces of text, changing and finished.
        var pieces = 0
        var finals = 0
        /// Words in the finished pieces.
        var words = 0
        /// When the newest piece arrived, on the session's clock.
        var lastAt: TimeInterval?
        /// How long after the last changing version the finished text came: the shortest and the longest.
        var finalLagLow: TimeInterval?
        var finalLagHigh: TimeInterval?
    }

    private struct State: Sendable {
        var facts = Facts()
        var lines: [Line] = []
        var next = 0
        var lastPartialAt: TimeInterval?
    }

    private let state = Mutex(State())
    /// How many pieces of text are kept for the screen.
    static let kept = 40

    var facts: Facts {
        state.withLock { $0.facts }
    }

    /// The newest pieces of text, oldest first. Never written anywhere.
    var lines: [Line] {
        state.withLock { $0.lines }
    }

    func took(_ text: HeardText) {
        state.withLock { state in
            state.facts.pieces += 1
            state.facts.lastAt = text.time
            var lag: TimeInterval?
            if text.isFinal {
                state.facts.finals += 1
                state.facts.words += text.text.split { $0 == " " || $0.isNewline }.count
                if let partial = state.lastPartialAt {
                    let seconds = max(0, text.time - partial)
                    lag = seconds
                    state.facts.finalLagLow = min(state.facts.finalLagLow ?? seconds, seconds)
                    state.facts.finalLagHigh = max(state.facts.finalLagHigh ?? seconds, seconds)
                }
                state.lastPartialAt = nil
            } else {
                state.lastPartialAt = text.time
            }
            // A changing piece takes the place of its earlier version.
            if let last = state.lines.last, !last.isFinal { state.lines.removeLast() }
            state.next += 1
            state.lines.append(
                Line(id: state.next, text: text.text, isFinal: text.isFinal, time: text.time, secondsAfterLastChange: lag))
            if state.lines.count > Self.kept { state.lines.removeFirst(state.lines.count - Self.kept) }
        }
    }

    /// Forgets everything. Called when a session ends.
    func clear() {
        state.withLock { $0 = State() }
    }
}

/// A recogniser with a meter on it. Everything goes through unchanged.
struct MeteredSource: TranscriptSource {
    let inner: any TranscriptSource
    let meter: HearingMeter

    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        let texts = try await inner.start(vocabulary: vocabulary)
        let meter = self.meter
        let (stream, continuation) = AsyncStream.makeStream(of: HeardText.self)
        let task = Task {
            for await text in texts {
                meter.took(text)
                continuation.yield(text)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    func audioLevels() async -> AsyncStream<AudioLevel>? {
        await inner.audioLevels()
    }

    func stop() async {
        await inner.stop()
    }
}
