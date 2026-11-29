import AVFAudio
import CoreMedia
import Foundation
import Speech
import SpotterCore

/// Apple's on-device recogniser (`SpeechAnalyzer`, iOS 26) as SpotterCore's `TranscriptSource`: the first
/// choice for the "stream" and "headset" hearing set-ups. The sound comes from an `AudioFeed`; this class
/// does not know whether that is the camera stream or the Bluetooth microphone.
///
/// Two engines, chosen by a setting:
///
/// | Engine | What it is like |
/// |---|---|
/// | `speech` (`SpeechTranscriber`) | The more exact one on test voices. Writes with capitals and full stops. Takes no word hints. Its text is taken as it comes: it is never pushed to finish early, which was seen to turn "Next." into dots. |
/// | `dictation` (`DictationTranscriber`) | Writes word by word and uses the word hints. A lone short word may not come out until more is said, so when the microphone goes quiet this class asks it to finish what it has. |
///
/// What it does for the loop:
/// - Every piece of text goes on as `HeardText`, changing ones and finished ones, stamped with the session's clock.
/// - `audioLevels()` hands on how loud the sound is. SpotterCore hears the end of a question in that.
/// - The stream stays open for the whole session. When the recogniser stops by itself it is started again.
///
/// Neither engine runs in the iOS simulator. On a phone the language model is fetched by the system the
/// first time (`prepare`), once, and shared with other apps.
actor AnalyzerSpeechSource: TranscriptSource {
    enum Engine: String, Sendable {
        case speech, dictation
    }

    /// Numbers for the screens and the tests. No words.
    struct Facts: Sendable, Equatable {
        var engine: String
        var listening = false
        /// The format the recogniser asked for.
        var format: String?
        var restarts = 0
        var texts = 0
        var finals = 0
        var problem: String?
    }

    private let feed: AudioFeed
    private let engine: Engine
    private let locale: Locale
    private let extraWords: [String]
    private let settings: SpotterSettings
    private let clock: any SpotterClock
    private let stopped: (@Sendable (String) -> Void)?

    private var wanted = false
    /// How often `stop` was called. A start looks at it to see whether a stop came while it was waiting.
    private var stops = 0
    private var out: AsyncStream<HeardText>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var feeding: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private var quietWatch: Task<Void, Never>?
    private var vocabulary: [String] = []
    private var counts: Facts

    /// - Parameter stopped: called once when the recogniser stops by itself in the middle of a session, with
    ///   what the system said. It is started again without being asked; this is how the wearer gets to know.
    init(
        feed: AudioFeed, engine: Engine = .speech, locale: Locale = Locale(identifier: "en-US"),
        extraWords: [String] = [], settings: SpotterSettings = SpotterSettings(), clock: any SpotterClock = SystemClock(),
        stopped: (@Sendable (String) -> Void)? = nil
    ) {
        self.feed = feed
        self.engine = engine
        self.locale = locale
        self.extraWords = extraWords
        self.settings = settings
        self.clock = clock
        self.stopped = stopped
        counts = Facts(engine: engine.rawValue)
    }

    var facts: Facts { counts }

    /// What this phone can do, without starting anything. For the Settings screen.
    static func availability(locale: Locale) async -> (speech: Bool, dictation: Bool) {
        let speech = SpeechTranscriber.isAvailable ? await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil : false
        let dictation = await DictationTranscriber.supportedLocale(equivalentTo: locale) != nil
        return (speech, dictation)
    }

    /// Fetches the language model when it is not on the phone yet. Do this once, on Wi-Fi, before the first
    /// session: it can take a while. Returns a line for the screen.
    static func prepare(engine: Engine, locale: Locale) async -> String {
        do {
            let modules = try await modules(engine: engine, locale: locale).modules
            switch await AssetInventory.status(forModules: modules) {
            case .unsupported:
                return "This phone has no \(engine.rawValue) recogniser for \(locale.identifier)."
            case .installed:
                return "Ready."
            default:
                if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                    try await request.downloadAndInstall()
                }
                return await AssetInventory.status(forModules: modules) == .installed ? "Ready." : "Not ready yet. Try again."
            }
        } catch {
            return "Not available: \(error)."
        }
    }

    // MARK: - TranscriptSource

    /// A `stop()` that arrives while the recogniser is still starting (its model may have to be loaded, or
    /// fetched) is not lost: the recogniser is closed again as soon as it is up, and this throws
    /// `CancellationError`.
    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        if wanted { await stop() }
        let asked = stops
        self.vocabulary = vocabulary
        counts = Facts(engine: engine.rawValue)
        let (stream, continuation) = AsyncStream.makeStream(of: HeardText.self)
        do {
            try await open(into: continuation)
        } catch {
            continuation.finish()
            await close()
            counts.problem = String(describing: error)
            throw error
        }
        guard stops == asked else {
            continuation.finish()
            await close()
            counts.listening = false
            throw CancellationError()
        }
        out = continuation
        wanted = true
        return stream
    }

    func audioLevels() async -> AsyncStream<AudioLevel>? {
        feed.levels()
    }

    func stop() async {
        stops += 1
        wanted = false
        await close()
        out?.finish()
        out = nil
        counts.listening = false
    }

    // MARK: - The recogniser

    private struct Modules {
        var modules: [any SpeechModule]
        var texts: AsyncThrowingStream<HeardPiece, any Error>
    }

    private static func modules(engine: Engine, locale: Locale) async throws -> Modules {
        switch engine {
        case .speech:
            guard SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
            else { throw HearingProblem.unavailable("the speech recogniser is not on this device for \(locale.identifier)") }
            let transcriber = SpeechTranscriber(
                locale: supported, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.transcriptionConfidence])
            return Modules(modules: [transcriber], texts: pieces(from: transcriber.results))
        case .dictation:
            guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
                throw HearingProblem.unavailable("the dictation recogniser is not on this device for \(locale.identifier)")
            }
            // No punctuation: the commands are matched on bare words.
            let transcriber = DictationTranscriber(
                locale: supported, contentHints: [], transcriptionOptions: [],
                reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [.transcriptionConfidence])
            return Modules(modules: [transcriber], texts: pieces(from: transcriber.results))
        }
    }

    private func open(into out: AsyncStream<HeardText>.Continuation) async throws {
        let made = try await Self.modules(engine: engine, locale: locale)

        // The language model. A request has to be made even when the model is on the phone already.
        let status = await AssetInventory.status(forModules: made.modules)
        if status == .unsupported {
            throw HearingProblem.unavailable("this device has no model for the \(engine.rawValue) recogniser")
        }
        if status != .installed, let request = try await AssetInventory.assetInstallationRequest(supporting: made.modules) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: made.modules) else {
            throw HearingProblem.unavailable("the \(engine.rawValue) recogniser gave no audio format")
        }
        counts.format = AudioBuffers.describe(format)

        let analyzer = SpeechAnalyzer(
            modules: made.modules, options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime))
        let context = AnalysisContext()
        context.contextualStrings[.general] = Array((vocabulary + extraWords).prefix(100))
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)
        let (inputs, inputsIn) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(128))
        try await analyzer.start(inputSequence: inputs)
        self.analyzer = analyzer
        input = inputsIn

        // The sound: brought to the recogniser's format, piece by piece, off this actor.
        let feed = self.feed
        feeding = Task.detached(priority: .userInitiated) {
            let converter = BufferConverter(target: format)
            for await piece in feed.buffers() {
                guard !Task.isCancelled else { return }
                guard let converted = try? converter.convert(piece.buffer) else { continue }
                inputsIn.yield(AnalyzerInput(buffer: converted))
            }
        }

        // The text.
        let clock = self.clock
        let texts = made.texts
        reading = Task { [weak self] in
            var failure: String?
            do {
                for try await piece in texts {
                    // The recognisers send empty results now and then.
                    guard !piece.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    out.yield(HeardText(piece.text, isFinal: piece.isFinal, confidence: piece.confidence, time: clock.now()))
                    await self?.counted(final: piece.isFinal)
                }
            } catch {
                failure = String(describing: error)
            }
            guard !Task.isCancelled else { return }
            await self?.stoppedByItself(failure, out)
        }

        // The dictation engine holds a short word back until more is said. When the microphone has gone
        // quiet, ask it to finish what it has. The other engine is never asked: it spoils short words then.
        if engine == .dictation {
            let settings = self.settings
            quietWatch = Task { [weak self] in
                var vad = EnergyVAD(settings: settings)
                for await level in feed.levels() {
                    if case .voiceEnded = vad.push(level) { await self?.finishWhatWasSaid() }
                }
            }
        }
        counts.listening = true
        counts.problem = nil
    }

    private func close() async {
        feeding?.cancel()
        feeding = nil
        quietWatch?.cancel()
        quietWatch = nil
        reading?.cancel()
        reading = nil
        input?.finish()
        input = nil
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
    }

    private func counted(final: Bool) {
        counts.texts += 1
        if final { counts.finals += 1 }
    }

    private func finishWhatWasSaid() async {
        try? await analyzer?.finalize(through: nil)
    }

    /// The recogniser ended without being asked to. Start it again, a little later each time, for as long as
    /// the session wants to listen.
    private func stoppedByItself(_ failure: String?, _ out: AsyncStream<HeardText>.Continuation) async {
        guard wanted else { return }
        counts.listening = false
        let what = failure ?? "the recogniser stopped"
        counts.problem = what
        stopped?(what)
        reading = nil
        await close()
        var wait = 0.5
        while wanted {
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
            guard wanted else { return }
            do {
                try await open(into: out)
                // Stopped while it was being opened again: it must not be left running.
                guard wanted else {
                    await close()
                    counts.listening = false
                    return
                }
                counts.restarts += 1
                return
            } catch {
                counts.problem = String(describing: error)
                await close()
                wait = min(wait * 2, 10)
            }
        }
    }

    // MARK: - From the kit's results to plain values

    private static func pieces<Results: AsyncSequence & Sendable>(from results: Results) -> AsyncThrowingStream<HeardPiece, any Error>
    where Results.Element: AnalyzerText, Results.Failure == any Error {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await result in results { continuation.yield(result.piece) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// One result of either engine, as plain values.
private struct HeardPiece: Sendable {
    var text: String
    var isFinal: Bool
    var confidence: Double?

    init(_ text: AttributedString, isFinal: Bool) {
        var lowest: Double?
        for run in text.runs {
            if let confidence = run.transcriptionConfidence { lowest = min(lowest ?? 1, confidence) }
        }
        self.text = String(text.characters)
        self.isFinal = isFinal
        confidence = isFinal ? lowest : nil
    }
}

private protocol AnalyzerText: Sendable {
    var piece: HeardPiece { get }
}

extension SpeechTranscriber.Result: AnalyzerText {
    fileprivate var piece: HeardPiece { HeardPiece(text, isFinal: isFinal) }
}

extension DictationTranscriber.Result: AnalyzerText {
    fileprivate var piece: HeardPiece { HeardPiece(text, isFinal: isFinal) }
}
