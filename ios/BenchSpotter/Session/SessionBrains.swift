import Foundation
import SpotterCore
import Synchronization

/// The session's voice with a counter on it. Everything goes through unchanged.
///
/// The count is what the First run screen's "own voice" check reads: whether an answer was cut short. It
/// works the same whichever voice is behind it.
final class CountingSpeech: SpeechOutput {
    struct Counts: Sendable, Equatable {
        /// Sentences given to the voice.
        var sentences = 0
        /// Times the voice was stopped while it had something to say.
        var stops = 0
    }

    let inner: any SpeechOutput
    private let state = Mutex<(counts: Counts, busy: Bool)>((Counts(), false))

    init(_ inner: any SpeechOutput) {
        self.inner = inner
    }

    var counts: Counts {
        state.withLock { $0.counts }
    }

    func speak(_ sentence: String) async {
        state.withLock { state in
            state.counts.sentences += 1
            state.busy = true
        }
        await inner.speak(sentence)
    }

    func stopSpeaking() async {
        state.withLock { state in
            if state.busy { state.counts.stops += 1 }
            state.busy = false
        }
        await inner.stopSpeaking()
    }

    func waitUntilIdle() async -> Bool {
        let completed = await inner.waitUntilIdle()
        state.withLock { $0.busy = false }
        return completed
    }
}

/// Lets the brain get ready while the glasses are still starting.
///
/// The brain's `/start` reads the owner's notes, which takes seconds; the glasses take seconds too. So the
/// session runner calls `warm` first and starts the glasses meanwhile. When the loop then calls `start`, it
/// gets the answer of that one call: `/start` is sent once, and the "listening" tone still means that the
/// brain is ready (and the glasses, and the recogniser: the loop sees to those).
///
/// Nothing waits for a brain that does not answer. A session that ends first gives the call up (`start`
/// passes a cancellation on), and a session that did not come about is ended in a task of its own (`cool`).
final class WarmBrain: BrainClient {
    private let inner: any BrainClient
    private let warming = Mutex<(session: String, call: Task<BrainStart, any Error>)?>(nil)

    init(_ inner: any BrainClient) {
        self.inner = inner
    }

    /// Sends `/start` now. The loop's own `start` for the same session will wait for this call.
    func warm(session: String) {
        let inner = self.inner
        warming.withLock { warming in
            guard warming == nil else { return }
            warming = (session, Task { try await inner.start(session: session, resume: nil) })
        }
    }

    /// The session did not come about after all: end what `warm` began.
    func cool() async {
        guard let begun = warming.withLock({ warming in
            let begun = warming
            warming = nil
            return begun
        }) else { return }
        // Let the call land first, so that the brain has a session to end.
        _ = try? await begun.call.value
        try? await inner.end(session: begun.session)
    }

    func start(session: String, resume: WalkPlace?) async throws -> BrainStart {
        let begun = warming.withLock { warming -> Task<BrainStart, any Error>? in
            guard let now = warming, now.session == session else { return nil }
            warming = nil
            return now.call
        }
        guard let begun else { return try await inner.start(session: session, resume: resume) }
        // The session ended while the brain had not answered: the call is given up, not left to run for a
        // minute. The loop tells the brain that the session is over all the same.
        return try await withTaskCancellationHandler {
            try await begun.value
        } onCancel: {
            begun.cancel()
        }
    }

    func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> {
        inner.ask(request)
    }

    func end(session: String) async throws {
        try await inner.end(session: session)
    }

    func health() async throws -> BrainHealth {
        try await inner.health()
    }
}

/// A brain that is not one: it answers on the phone, with fixed sentences, and reaches for no network.
///
/// The First run screen uses it, so that its checks need neither the Mac nor Claude, and use none of the
/// owner's plan. It says back what it was sent, which is itself a check: the wearer hears how the recogniser
/// wrote the question, and whether a picture went with it.
struct StandInBrain: BrainClient {
    /// What it says when asked "own voice": long enough to talk over.
    static let passage = [
        "This is the stand-in guide reading a longer answer, so that you can talk over it.",
        "Say the key word and then stop, and see whether the reading stops.",
        "A soldering iron needs a clean tip to carry heat into the joint.",
        "Flux lets the solder flow, and too much heat lifts the pad from the board.",
        "A cold joint looks dull and grainy, and a good one is smooth and bright.",
        "Always check a repair with a meter before the cover goes back on.",
        "That is the end of the longer answer.",
    ]

    /// The words that ask for the long passage.
    static let passageRequest = "read the long passage"

    func start(session: String, resume: WalkPlace?) async throws -> BrainStart {
        BrainStart(brain: "stand-in", model: nil)
    }

    func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> {
        let sentences = Self.answer(to: request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.meta(.none))
                for sentence in sentences {
                    guard !Task.isCancelled else { break }
                    continuation.yield(.text(sentence + " "))
                    // A little apart, as an answer arrives from a real brain.
                    try? await Task.sleep(for: .milliseconds(30))
                }
                continuation.yield(.done(BrainDone(interrupted: Task.isCancelled, firstTextMs: 0, totalMs: 0)))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func end(session: String) async throws {}

    func health() async throws -> BrainHealth {
        BrainHealth(version: nil, brain: "stand-in", model: nil, signedIn: nil)
    }

    static func answer(to request: AskRequest) -> [String] {
        if request.text.lowercased().contains(passageRequest) { return passage }
        let picture: String
        if let image = request.image {
            picture = "A picture came with it, \(max(1, image.count / 1024)) kilobytes."
        } else {
            picture = "No picture came with it."
        }
        return ["This is the stand-in guide, not the brain.", "I heard: \(request.text).", picture]
    }
}
