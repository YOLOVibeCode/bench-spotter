import Foundation
import MWDATCore
import MWDATSpeech
import SpotterCore

/// The speech recognition on the glasses (beta in the kit) as SpotterCore's `TranscriptSource`: the "glasses"
/// hearing set-up. Only text reaches the phone, so there are no sound levels.
///
/// What it has to make up for:
/// - The recogniser has to be started, and it has no setting for a language, a vocabulary or a key word.
/// - It is reported to stop sending text about a minute after it starts, with no error. So it is restarted
///   on a timer (`restartSeconds`, from `SpotterSettings.hearingRestartSeconds`), between sentences when
///   that can be done: while text is still changing, the restart waits, for at most
///   `GlassesConfig.speechRestartGraceSeconds`.
/// - A sentence that was still open when the recogniser is restarted would be lost. Its words so far are
///   passed on as finished text first.
/// - It does not come back by itself after a pause or a full photo. `GlassesLink` calls `attach` again then.
/// - It may not start again when it is asked to, in the middle of a session: after a pause, or in the new
///   session after the glasses came back. Nobody is waiting for an answer then, so the failure is reported
///   through the link (`GlassesLink.report`), once for each kind, and the watchdog tries again every
///   `GlassesConfig.speechRetrySeconds` until it listens. The link is told then that the problem is over
///   (`GlassesLink.resolve`). Only the very first start throws.
/// - A confidence of -1 means "not given", and is passed on as `nil`.
///
/// The stream handed out by `start` stays open through all of that, for the whole session.
actor GlassesSpeechSource: TranscriptSource, GlassesFeature {

    /// Numbers for the first run screen and the tests. No words.
    struct Facts: Sendable, Equatable {
        var listening = false
        /// How often the recogniser was restarted: by the timer, or because it had stopped.
        var restarts = 0
        /// Pieces of text passed on.
        var texts = 0
        /// The language the glasses say they listen for, such as "en_US". The app cannot choose it.
        var locale: String?
        var problem: GlassesProblem?
    }

    private enum Incoming: Sendable {
        case text(String, isFinal: Bool, confidence: Float)
        case state(SpeechState)
        case error(SpeechError)
    }

    private let link: GlassesLink
    private let config: GlassesConfig
    private let clock: any SpotterClock
    private let restartSeconds: TimeInterval

    private var wanted = false
    private var out: AsyncStream<HeardText>.Continuation?
    private var incoming: AsyncStream<Incoming>.Continuation?
    private var reader: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?

    private var session: DeviceSession?
    private var speech: Speech?
    private var tokens: ListenerTokenBag?
    private var listeningSince: ContinuousClock.Instant?
    private var restarting = false
    /// The recogniser is being added to a session.
    private var connecting = false
    /// `start` has handed out its stream. From then on a failure cannot be thrown to the caller any more:
    /// it is reported through the link.
    private var handedOut = false
    /// The problem that was last reported, so that the same one is not reported at every try.
    private var reported: GlassesProblem?
    /// When to try again after the recogniser could not be started in a running session.
    private var retryAt: ContinuousClock.Instant?

    private var openText: String?
    private var lastTextAt: ContinuousClock.Instant?
    private var passedOn: (text: String, at: ContinuousClock.Instant)?
    private var counts = Facts()

    /// - Parameter restartSeconds: how often the recogniser is restarted. Give it
    ///   `SpotterSettings.hearingRestartSeconds`.
    init(
        link: GlassesLink, restartSeconds: TimeInterval = SpotterSettings().hearingRestartSeconds,
        config: GlassesConfig? = nil, clock: any SpotterClock = SystemClock()
    ) {
        self.link = link
        self.restartSeconds = restartSeconds
        self.config = config ?? link.config
        self.clock = clock
    }

    var facts: Facts {
        var facts = counts
        facts.listening = speech?.state == .started
        facts.locale = speech?.locale
        return facts
    }

    // MARK: - TranscriptSource

    /// Starts listening. When a glasses session is running, the recogniser is started now, and this throws
    /// when it cannot be. With no session yet, listening begins when one starts.
    ///
    /// `vocabulary` is ignored: the glasses' recogniser takes no hints.
    func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
        if wanted { await stop() }
        let (stream, continuation) = AsyncStream.makeStream(of: HeardText.self)
        let (results, resultsIn) = AsyncStream.makeStream(of: Incoming.self)
        out = continuation
        incoming = resultsIn
        wanted = true
        counts = Facts()
        reader = Task { [weak self] in
            for await item in results { await self?.took(item) }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                await self?.look()
            }
        }
        await link.add(self)
        if let problem = counts.problem, await link.status.session == .running {
            await stop()
            throw problem
        }
        handedOut = true
        return stream
    }

    func stop() async {
        guard wanted else { return }
        wanted = false
        handedOut = false
        reported = nil
        retryAt = nil
        watchdog?.cancel()
        watchdog = nil
        if let speech {
            // Wait for the glasses to stop listening before the recogniser is taken off the session. Taken
            // off at once, the "stop" never reaches them.
            speech.stop()
            await waitUntil(seconds: min(2, config.speechStartSeconds)) { speech.state == .stopped }
        }
        let session = self.session
        await link.remove(self)  // calls `detach`
        try? session?.removeSpeech()
        self.session = nil
        incoming?.finish()
        incoming = nil
        reader = nil
        out?.finish()
        out = nil
    }

    // MARK: - GlassesFeature

    func attach(to session: DeviceSession, reason: AttachReason) async {
        guard wanted else { return }
        if reason != .started, self.session === session, let speech {
            // After a pause or a photo the recogniser is still attached but no longer listens.
            await restart(speech)
            return
        }
        await drop()
        self.session = session
        await connect()
    }

    /// Adds the recogniser to the session and starts it. When that does not work, the reason is written
    /// down, reported, and the watchdog tries again later.
    private func connect() async {
        guard wanted, !connecting, let session else { return }
        connecting = true
        defer { connecting = false }
        retryAt = nil
        // The recogniser needs the microphone to be allowed in the Meta AI app. Never ask here: that
        // would open the Meta AI app in the middle of a session. Looking opens nothing, and what was
        // allowed may have changed since the session began.
        await link.refreshPermissions()
        if await link.status.microphone == .denied {
            await failed(.microphoneNotAllowed)
            return
        }
        guard wanted, self.session === session else {
            // A new session took this one's place meanwhile. The watchdog connects to that one.
            if wanted { retryAt = ContinuousClock.now }
            return
        }
        let made: Speech?
        do throws(DeviceSessionError) {
            made = try session.addSpeech()
        } catch {
            guard error == .capabilityAlreadyActive else {
                await failed(.speechUnavailable(error.description))
                return
            }
            // One is still attached from before. It has to go first.
            try? session.removeSpeech()
            made = try? session.addSpeech()
        }
        guard let made, let incoming else {
            await failed(.speechUnavailable("these glasses gave no speech recognition"))
            return
        }
        let tokens = ListenerTokenBag()
        made.transcriptionPublisher.listen { result in
            incoming.yield(.text(result.text, isFinal: result.isFinal, confidence: result.confidence))
        }.store(in: tokens)
        made.statePublisher.listen { incoming.yield(.state($0)) }.store(in: tokens)
        made.errorPublisher.listen { incoming.yield(.error($0)) }.store(in: tokens)
        speech = made
        self.tokens = tokens
        // Attaching leaves it stopped. It has to be started.
        made.start()
        let started = await waitUntil(seconds: config.speechStartSeconds) { made.state == .started }
        // Stopped, or moved to another session, while it was starting: this one must not be left listening.
        guard wanted, speech === made else {
            made.stop()
            if wanted { retryAt = ContinuousClock.now }
            return
        }
        if started {
            await nowListening()
        } else if listeningSince == nil {
            await failed(.speechUnavailable("the glasses' speech recognition did not start"))
        }
    }

    func detach() async {
        await drop()
        session = nil
        retryAt = nil
    }

    private func nowListening() async {
        listeningSince = ContinuousClock.now
        counts.problem = nil
        retryAt = nil
        // What was reported is over. The link is told, so that the Session screen takes its line away.
        if let over = reported {
            reported = nil
            await link.resolve(over)
        }
    }

    /// The recogniser is not listening and should be. Written down for the screens; tried again later; and,
    /// once `start` has handed out its stream, reported through the link, once for each kind of failure: the
    /// wearer has to hear that the guide has gone deaf.
    private func failed(_ problem: GlassesProblem) async {
        counts.problem = problem
        retryAt = ContinuousClock.now + .milliseconds(Int(max(1, config.speechRetrySeconds) * 1000))
        guard handedOut, wanted, reported != problem else { return }
        reported = problem
        await link.report(problem)
    }

    private func drop() async {
        passOnOpenText()
        speech = nil
        listeningSince = nil
        await tokens?.cancelAll()
        tokens = nil
    }

    // MARK: - What the recogniser sends

    private func took(_ item: Incoming) async {
        switch item {
        case .text(let text, let isFinal, let confidence):
            guard wanted, let out, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                if isFinal { openText = nil }
                return
            }
            let now = ContinuousClock.now
            lastTextAt = now
            if isFinal {
                openText = nil
                if let passedOn, passedOn.text == text, passedOn.at.duration(to: now) < .seconds(3) {
                    // The recogniser finished the sentence after all. Its words were passed on already.
                    self.passedOn = nil
                    return
                }
            } else {
                openText = text
            }
            counts.texts += 1
            // -1 is the glasses' way of saying "no confidence given".
            out.yield(HeardText(text, isFinal: isFinal, confidence: confidence < 0 ? nil : Double(confidence), time: clock.now()))
        case .state(let state):
            // Stopped by itself, after it was listening: start it again.
            if state == .stopped, wanted, !restarting, listeningSince != nil, let speech {
                Task { await self.restart(speech) }
            }
            // Started after all, later than the wait allowed for: it is listening, and its timer runs.
            if state == .started, wanted, listeningSince == nil, speech != nil { await nowListening() }
        case .error(let error):
            if error == .unavailable { counts.problem = GlassesProblem(error) }
        }
    }

    /// A sentence that is still open goes on as finished text, so its words are not lost.
    private func passOnOpenText() {
        guard let text = openText, let out else { return }
        openText = nil
        passedOn = (text, ContinuousClock.now)
        counts.texts += 1
        out.yield(HeardText(text, isFinal: true, confidence: nil, time: clock.now()))
    }

    // MARK: - The watchdog

    /// Looks whether it is time to restart the recogniser, or to try once more to start it.
    private func look() async {
        guard wanted, !restarting, !connecting else { return }
        if listeningSince == nil {
            // It could not be started in this session. Try again when the time has come.
            guard let retryAt, ContinuousClock.now >= retryAt, session != nil else { return }
            self.retryAt = nil
            // From the beginning: whatever is still attached from the last try goes first.
            await drop()
            await connect()
            return
        }
        guard let speech, let since = listeningSince else { return }
        let age = since.duration(to: .now)
        guard age >= .milliseconds(Int(restartSeconds * 1000)) else { return }
        // Not in the middle of a sentence, when it can be helped.
        if openText != nil, let last = lastTextAt,
            last.duration(to: .now) < .milliseconds(Int(config.speechQuietSeconds * 1000)),
            age < .milliseconds(Int((restartSeconds + config.speechRestartGraceSeconds) * 1000))
        {
            return
        }
        await restart(speech)
    }

    /// Stops the recogniser and starts it again. Stopping keeps it attached.
    private func restart(_ speech: Speech) async {
        guard !restarting, wanted, self.speech === speech else { return }
        restarting = true
        defer { restarting = false }
        for attempt in 0..<3 {
            speech.stop()
            await waitUntil(seconds: min(2, config.speechStartSeconds)) { speech.state == .stopped }
            // Text that came while it was stopping has been taken by now. What is still open would be lost.
            await Task.yield()
            passOnOpenText()
            guard wanted, self.speech === speech else { return }
            speech.start()
            if await waitUntil(seconds: config.speechStartSeconds, { speech.state == .started }) {
                await nowListening()
                counts.restarts += 1
                return
            }
            guard wanted, self.speech === speech else { return }
            try? await Task.sleep(for: .milliseconds(500 * (attempt + 1)))
        }
        await failed(.speechUnavailable("the glasses' speech recognition did not start again"))
    }
}
