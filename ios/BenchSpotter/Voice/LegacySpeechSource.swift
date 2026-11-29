import AVFAudio
import Foundation
import Speech
import SpotterCore
import Synchronization

/// The iPhone's older recogniser (`SFSpeechRecognizer`) as SpotterCore's `TranscriptSource`: the second
/// choice for the "stream" and "headset" hearing set-ups, for a phone where the new one does not work.
///
/// - It is kept on the phone. A request that would send sound to a server is never made: when the phone
///   cannot recognise this language by itself, `start` refuses.
/// - One of its tasks takes one stretch of speech. So the tasks roll: when the microphone goes quiet the
///   task is told that the sound has ended, it gives its finished text, and the next task begins. The few
///   hundredths of a second in between are lost. A task that has run for `hearingRestartSeconds` with
///   nothing said is closed too.
/// - It needs the owner's permission for speech recognition, asked for at the first start.
final class LegacySpeechSource: TranscriptSource, Sendable {

    /// Numbers for the screens and the tests. No words.
    struct Facts: Sendable, Equatable {
        var listening = false
        /// Recognition tasks started so far.
        var tasks = 0
        var texts = 0
        var finals = 0
        var problem: String?
    }

    private struct State: @unchecked Sendable {
        var wanted = false
        var out: AsyncStream<HeardText>.Continuation?
        var recognizer: SFSpeechRecognizer?
        var request: SFSpeechAudioBufferRecognitionRequest?
        var task: SFSpeechRecognitionTask?
        var taskBegan = ContinuousClock.now
        var hints: [String] = []
        var feeding: Task<Void, Never>?
        var watching: Task<Void, Never>?
        var facts = Facts()
        /// Goes up with every task, so that a late word from an old one is not taken for the new one's.
        var generation = 0
        /// How often `stop` was called. A start looks at it to see whether a stop came while it was waiting.
        var stops = 0
    }

    private let feed: AudioFeed
    private let locale: Locale
    private let extraWords: [String]
    private let settings: SpotterSettings
    private let clock: any SpotterClock
    private let stopped: (@Sendable (String) -> Void)?
    private let state = Mutex(State())

    /// - Parameter stopped: called when its tasks begin to fail at once in the middle of a session, with
    ///   what the system said. It goes on trying without being asked; this is how the wearer gets to know.
    init(
        feed: AudioFeed, locale: Locale = Locale(identifier: "en-US"), extraWords: [String] = [],
        settings: SpotterSettings = SpotterSettings(), clock: any SpotterClock = SystemClock(),
        stopped: (@Sendable (String) -> Void)? = nil
    ) {
        self.feed = feed
        self.locale = locale
        self.extraWords = extraWords
        self.settings = settings
        self.clock = clock
        self.stopped = stopped
    }

    var facts: Facts {
        state.withLock { $0.facts }
    }

    /// True when this phone can recognise the language by itself, with nothing sent anywhere.
    static func worksOnDevice(locale: Locale) -> Bool {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else { return false }
        return recognizer.isAvailable && recognizer.supportsOnDeviceRecognition
    }

    private static func authorize() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        default: break
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    // MARK: - TranscriptSource

    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        await stop()
        let asked = state.withLock { $0.stops }
        // First whether the phone can do it at all. Only then is the owner asked for anything.
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw note(HearingProblem.unavailable("the older recogniser is not available for \(locale.identifier)"))
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw note(HearingProblem.unavailable("the older recogniser would send sound to a server for \(locale.identifier)"))
        }
        guard await Self.authorize() else { throw note(HearingProblem.notAllowed) }
        // The owner may have taken a while to answer. A stop that came meanwhile still counts.
        guard state.withLock({ $0.stops }) == asked else { throw CancellationError() }
        recognizer.defaultTaskHint = .dictation
        recognizer.queue = OperationQueue()  // its answers come on a queue of their own, not on the main one

        let (stream, continuation) = AsyncStream.makeStream(of: HeardText.self)
        state.withLock { state in
            state.wanted = true
            state.out = continuation
            state.recognizer = recognizer
            state.hints = Array((vocabulary + extraWords).prefix(100))
            state.facts = Facts()
        }
        beginTask()

        let feed = self.feed
        let feeding = Task.detached(priority: .userInitiated) { [weak self] in
            for await piece in feed.buffers() {
                guard !Task.isCancelled else { return }
                // The request takes the sound in whatever format it comes.
                self?.state.withLock { $0.request }?.append(piece.buffer)
            }
        }
        // The end of a stretch of speech, heard as quiet on the microphone.
        let settings = self.settings
        let watching = Task.detached { [weak self] in
            var vad = EnergyVAD(settings: settings)
            for await level in feed.levels() {
                var end = false
                if case .voiceEnded = vad.push(level) { end = true }
                // Apple's notes say to plan for a task of a minute at most. In a quiet moment an old task is
                // closed, and the next one begins.
                if !end, !vad.isVoice, let self {
                    let age = self.state.withLock { $0.taskBegan.duration(to: .now) }
                    end = age > .milliseconds(Int(settings.hearingRestartSeconds * 1000))
                }
                if end { self?.state.withLock { $0.request }?.endAudio() }
            }
        }
        state.withLock { state in
            state.feeding = feeding
            state.watching = watching
            state.facts.listening = true
        }
        return stream
    }

    func audioLevels() async -> AsyncStream<AudioLevel>? {
        feed.levels()
    }

    func stop() async {
        let old = state.withLock { state -> State in
            let old = state
            state.wanted = false
            state.out = nil
            state.request = nil
            state.task = nil
            state.recognizer = nil
            state.feeding = nil
            state.watching = nil
            state.generation += 1
            state.stops += 1
            state.facts.listening = false
            return old
        }
        old.feeding?.cancel()
        old.watching?.cancel()
        old.request?.endAudio()
        old.task?.cancel()
        old.out?.finish()
    }

    // MARK: - The rolling tasks

    private func note(_ problem: HearingProblem) -> HearingProblem {
        state.withLock { $0.facts.problem = problem.description }
        return problem
    }

    /// The request every task is made with. It is the one place that says where the sound may go: nowhere.
    static func makeRequest(hints: [String]) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true  // no sound leaves the phone
        request.addsPunctuation = false
        request.taskHint = .dictation
        request.contextualStrings = hints
        return request
    }

    private func beginTask() {
        let request = Self.makeRequest(hints: state.withLock { $0.hints })
        let clock = self.clock
        let started: (recognizer: SFSpeechRecognizer, generation: Int)? = state.withLock { state in
            guard state.wanted, let recognizer = state.recognizer else { return nil }
            state.generation += 1
            state.request = request
            state.taskBegan = .now
            state.facts.tasks += 1
            return (recognizer, state.generation)
        }
        guard let started else { return }
        let task = started.recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            var text: HeardText?
            if let result {
                let best = result.bestTranscription
                let lowest = result.isFinal ? best.segments.map { Double($0.confidence) }.min() : nil
                if !best.formattedString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    text = HeardText(best.formattedString, isFinal: result.isFinal, confidence: lowest, time: clock.now())
                }
            }
            let over = error != nil || result?.isFinal == true
            let failure = error.map { String(describing: $0) }
            self.took(text, over: over, failure: failure, from: started.generation)
        }
        state.withLock { state in
            if state.generation == started.generation { state.task = task }
        }
    }

    private func took(_ text: HeardText?, over: Bool, failure: String?, from generation: Int) {
        let again: (wait: Bool, go: Bool, report: String?) = state.withLock { state in
            guard state.generation == generation, state.wanted else { return (false, false, nil) }
            if let text {
                state.facts.texts += 1
                if text.isFinal { state.facts.finals += 1 }
                state.out?.yield(text)
            }
            guard over else { return (false, false, nil) }
            state.request = nil
            state.task = nil
            // A task that ends in silence says so with an error. That is not a problem; one that fails at
            // once, again and again, is. It is reported when it begins, not at every try.
            let short = state.taskBegan.duration(to: .now) < .milliseconds(500)
            let wasFine = state.facts.problem == nil
            state.facts.problem = short ? failure : nil
            return (short, true, wasFine ? state.facts.problem : nil)
        }
        if let report = again.report { stopped?(report) }
        guard again.go else { return }
        if again.wait {
            Task.detached { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.beginTask()
            }
        } else {
            beginTask()
        }
    }
}
