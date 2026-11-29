import Foundation

/// What the loop is doing.
public enum LoopState: String, Sendable, Codable, CaseIterable {
    /// Made, not started.
    case off
    /// Waiting for the brain to be ready.
    case starting
    /// Listening.
    case idle
    /// The key word was heard: a question is being taken down.
    case hearing
    /// The question has gone to the brain; nothing has been spoken yet.
    case working
    case speaking
    /// The glasses session is paused. The walkthrough is kept.
    case paused
    /// The glasses are out of reach. The walkthrough is kept.
    case connectionLost
    case ended
}

/// What became of the picture for the last question.
public enum PictureOutcome: Sendable, Equatable {
    /// The last thing said needed no picture.
    case notWanted
    case attached(bytes: Int)
    /// A picture was wanted and there was none. The question went without it.
    case missing(String)
}

/// Something that went wrong, as the wearer heard it.
public struct LoopProblem: Sendable, Equatable {
    public var code: String
    public var say: String
    public var tone: Tone
    /// Seconds on the session's clock.
    public var at: TimeInterval

    public init(code: String, say: String, tone: Tone, at: TimeInterval) {
        self.code = code
        self.say = say
        self.tone = tone
        self.at = at
    }
}

/// The times of the last question, in seconds.
public struct TurnTimings: Sendable, Equatable {
    /// When the last words of the question arrived (clock time).
    public var wordsEndedAt: TimeInterval?
    /// When the words were taken and the "heard" tone played (clock time).
    public var acceptedAt: TimeInterval?
    /// How long the picture took.
    public var pictureSeconds: TimeInterval?
    /// From `acceptedAt` to the first piece of text from the brain.
    public var firstTextSeconds: TimeInterval?
    /// From `wordsEndedAt` to the first sentence handed to the voice. Requirement R10 is about this number.
    public var answerStartSeconds: TimeInterval?
    /// From `acceptedAt` to the end of the answer.
    public var totalSeconds: TimeInterval?
    /// The brain's own figures, from its `done` event.
    public var brainFirstTextMs: Int?
    public var brainTotalMs: Int?

    public init() {}
}

/// Everything the Session screen shows. Published on every change.
public struct LoopSnapshot: Sendable, Equatable {
    public var state: LoopState
    public var sessionID: String
    /// The newest text from the recogniser, as it wrote it. For fault-finding.
    public var lastHeard: String?
    public var lastQuestion: String?
    public var lastAnswer: String?
    public var walk: WalkState
    /// The words of the current step, as last given.
    public var stepText: String?
    public var lastError: LoopProblem?
    public var timings: TurnTimings
    public var picture: PictureOutcome
    /// Which brain answered `/start`, and with which model.
    public var brain: BrainStart?
    /// False after the brain could not be reached, until it answers again.
    public var brainReachable: Bool
    /// How many answers have ended.
    public var turns: Int

    /// For previews and tests of a screen. The loop makes its own.
    public init(
        state: LoopState = .off, sessionID: String = "", lastHeard: String? = nil, lastQuestion: String? = nil,
        lastAnswer: String? = nil, walk: WalkState = .none, stepText: String? = nil, lastError: LoopProblem? = nil,
        timings: TurnTimings = TurnTimings(), picture: PictureOutcome = .notWanted, brain: BrainStart? = nil,
        brainReachable: Bool = true, turns: Int = 0
    ) {
        self.state = state
        self.sessionID = sessionID
        self.lastHeard = lastHeard
        self.lastQuestion = lastQuestion
        self.lastAnswer = lastAnswer
        self.walk = walk
        self.stepText = stepText
        self.lastError = lastError
        self.timings = timings
        self.picture = picture
        self.brain = brain
        self.brainReachable = brainReachable
        self.turns = turns
    }
}

/// The one loop that owns a session's state.
///
/// The app makes one `VoiceLoop` for a session and feeds it: text from the recogniser (`heard`), levels from the
/// microphone (`audio`), and what the glasses report (`glasses`). The loop decides what was said, takes the
/// picture, asks the brain, speaks the answer a sentence at a time, plays the tones, and keeps the place in a
/// walkthrough. Nothing else changes that state. When the session ends the loop forgets all of it.
public actor VoiceLoop {
    public nonisolated let sessionID: String

    private let settings: SpotterSettings
    private let brain: any BrainClient
    private let speech: any SpeechOutput
    private let tones: any TonePlaying
    private let pictures: any PictureSource
    private let clock: any SpotterClock
    private let tickSeconds: TimeInterval?
    private var parser: IntentParser

    private enum Hold { case paused, connectionLost }

    /// Why the answer in flight may not speak.
    private enum Mute {
        /// The wearer stopped it: the key word and "stop", or a double tap. The rest of it is never spoken.
        case stopped
        /// The key word was heard while it was being fetched: the wearer is speaking to the guide.
        case wake
        /// The session is paused, or the glasses are out of reach.
        case hold
    }

    /// One thing to ask the brain.
    private struct Turn: Sendable {
        var kind: AskRequest.Kind
        var command: AskRequest.Command?
        var text: String
        var detail = AskRequest.Detail.short
        var picture: Bool
        var fullPhoto = false
        /// "Where was I": can be answered from memory when the brain cannot be reached.
        var placeFromMemory = false
    }

    // The session
    private var state = LoopState.off
    private var begun = false
    private var ready = false
    private var ending = false
    private var hold: Hold?
    private var brainStarted = false
    private var brainInfo: BrainStart?
    private var brainReachable = true
    private var tickTask: Task<Void, Never>?
    /// The brain could not be started, and the session was paused before the wearer could be told.
    private var unannounced: BrainProblem?

    // The recogniser, when `run` started one
    /// `run` has started a recogniser that has not said yet whether it listens.
    private var hearingPending = false
    /// The recogniser gave up before the session was ready. The wearer is told when it is.
    private var deaf: BrainProblem?
    /// The session is ready and the "listening" tone waits for the recogniser.
    private var toneOwed = false

    // The answer in flight
    private var generation = 0
    private var active = false
    private var mute: Mute?
    /// A sentence of the newest answer has been given to the voice.
    private var spoke = false
    /// True from the moment an answer of which nothing was spoken is silenced by a pause or by the key word,
    /// until its sentences have been spoken or dropped.
    private var parking = false
    /// The sentences of that answer, in order. They are spoken when the pause, or the wearer's own words,
    /// are over: a step must never move on without being heard.
    private var unsaid: [String] = []
    /// False when what is waiting in `unsaid` is not an answer (a sentence about a problem).
    private var unsaidIsAnswer = true
    /// The answer that waits in `unsaid` has arrived in full and moved the walkthrough: the brain has counted it.
    private var unsaidMoved = false
    /// Sentences the wearer is still owed: an answer of that kind, which a newer question took the place of
    /// before any of it was spoken. They are spoken first, before the answer to that question. When the
    /// wearer stops the guide before that, they are dropped, like the answer that was stopped.
    private var owed: [String] = []
    private var answerTask: Task<Void, Never>?

    // What the session remembers. All of it is dropped at the end (R9).
    private var walk = WalkState.none
    private var stepPlace: WalkPlace?
    private var stepSentences: [String] = []
    private var lastHeard: String?
    private var lastQuestion: String?
    private var lastAnswer: [String] = []
    private var spokenWords: Set<String> = []
    private var spokenOrder: [String] = []
    private var speechEndedAt: TimeInterval?
    private var followUpUntil: TimeInterval?
    private var replyUntil: TimeInterval?
    private var lastError: LoopProblem?
    private var timings = TurnTimings()
    private var picture = PictureOutcome.notWanted
    private var turns = 0

    private var watchers: [UUID: AsyncStream<LoopSnapshot>.Continuation] = [:]
    private var published: LoopSnapshot?

    /// - Parameters:
    ///   - sessionID: sent to the brain with every call. A new one is made when none is given.
    ///   - tickSeconds: how often the loop looks whether the wearer has gone quiet. Pass `nil` to call `tick()`
    ///     yourself, as tests with a hand-moved clock do.
    public init(
        settings: SpotterSettings = SpotterSettings(), brain: any BrainClient, speech: any SpeechOutput,
        tones: any TonePlaying, pictures: any PictureSource, clock: any SpotterClock = SystemClock(),
        sessionID: String = UUID().uuidString.lowercased(), tickSeconds: TimeInterval? = 0.1
    ) {
        self.settings = settings
        self.brain = brain
        self.speech = speech
        self.tones = tones
        self.pictures = pictures
        self.clock = clock
        self.sessionID = sessionID
        self.tickSeconds = tickSeconds
        self.parser = IntentParser(settings: settings)
    }

    // MARK: - What the app calls

    /// Starts the session: tells the brain, then plays the "listening" tone.
    public func start() async {
        guard markBegun() else { return }
        await finishStarting()
    }

    /// The part of `start` that waits for nothing. After it, a pause or a lost connection is no longer dropped.
    private func markBegun() -> Bool {
        guard !begun, !ending else { return false }
        begun = true
        state = .starting
        publish()
        return true
    }

    private func finishStarting() async {
        var problem: BrainProblem?
        do {
            brainInfo = try await brain.start(session: sessionID, resume: nil)
            brainStarted = true
        } catch {
            problem = BrainProblem.classify(error)
        }
        guard !ending else { return }
        ready = true
        startTicking()
        if let problem {
            lastError = LoopProblem(code: problem.code, say: problem.say, tone: problem.tone, at: clock.now())
            if problem.isConnection { brainReachable = false }
        }
        guard hold == nil else {
            // Paused meanwhile: the tone, or what is wrong with the brain, comes when the session resumes.
            unannounced = problem
            publish()
            return
        }
        state = .idle
        publish()
        await greet(problem)
    }

    /// What the wearer hears when the session is ready, or back: the "listening" tone, or what is wrong.
    ///
    /// When `run` has started a recogniser, the tone waits until that recogniser listens: the tone says
    /// "speak now", and words said before the recogniser is up would be lost.
    private func greet(_ problem: BrainProblem?) async {
        if let deaf {
            self.deaf = nil
            toneOwed = false
            await announce(deaf)
        } else if let problem {
            toneOwed = false
            await announce(problem)
        } else if hearingPending {
            toneOwed = true
        } else {
            toneOwed = false
            await tones.play(.listening)
        }
    }

    /// A piece of text from the recogniser.
    public func heard(_ text: HeardText) async {
        guard isListening else { return }
        if lastHeard != text.text {
            lastHeard = text.text
            publish()
        }
        parser.context = context()
        // The text's own time is when it was heard. Use it when it makes sense on this clock; the time the
        // loop got round to it otherwise.
        let now = clock.now()
        let at = text.time <= now && now - text.time < 2 ? text.time : now
        for intent in parser.heard(text, now: at) { await act(on: intent) }
    }

    /// A level from the microphone, in the hearing set-ups that have sound.
    public func audio(_ level: AudioLevel) {
        parser.audio(level)
    }

    /// Looks whether the wearer has gone quiet. The loop calls it by itself unless it was made with
    /// `tickSeconds: nil`.
    public func tick() async {
        guard isListening else { return }
        parser.context = context()
        for intent in parser.tick(now: clock.now()) { await act(on: intent) }
    }

    /// Something the glasses reported.
    public func glasses(_ event: GlassesEvent) async {
        guard !ending else { return }
        switch event {
        case .sessionStarted, .voiceStart:
            if !begun {
                await start()
            } else if hold != nil {
                await comeBack()
            }
        case .sessionResumed:
            if hold != nil { await comeBack() }
        case .sessionPaused:
            await suspend(.paused)
        case .connectionLost:
            await suspend(.connectionLost)
        case .sessionStopped:
            await end()
        case .doubleTap:
            guard isListening else { return }
            if state == .speaking {
                await quiet(to: .idle, .stopped)
            } else {
                parser.reset()
                await act(on: walk.isActive ? VoiceCommand.next : VoiceCommand.look, byHand: true)
            }
        case .captureButton(let press):
            guard isListening, press == .short else { return }
            parser.reset()
            await act(on: VoiceCommand.look, byHand: true)
        }
    }

    /// Ends the session: plays the "ended" tone, forgets everything, and tells the brain.
    ///
    /// The session is over for the wearer, and for whoever watches the loop, as soon as the tone has played:
    /// the recogniser, the glasses and the sound are not kept running while the brain is told. When the brain
    /// cannot be told, even at a second try, `snapshot.lastError` says so.
    public func end() async {
        guard !ending else { return }
        ending = true
        generation += 1
        answerTask?.cancel()
        answerTask = nil
        active = false
        tickTask?.cancel()
        tickTask = nil
        parser.reset()
        await speech.stopSpeaking()
        if begun { await tones.play(.ended) }
        walk = .none
        stepPlace = nil
        stepSentences = []
        lastHeard = nil
        lastQuestion = nil
        lastAnswer = []
        spokenWords = []
        spokenOrder = []
        unsaid = []
        owed = []
        parking = false
        unannounced = nil
        deaf = nil
        toneOwed = false
        followUpUntil = nil
        replyUntil = nil
        picture = .notWanted
        state = .ended
        publish()
        for watcher in watchers.values { watcher.finish() }
        watchers = [:]
        guard begun else { return }
        // In a task of its own. "Goodbye" is heard, and a stop at the glasses arrives, inside tasks that `run`
        // cancels as soon as the session is over. A call made from there would be given up before it was sent.
        let brain = self.brain
        let session = sessionID
        let telling = Task { () -> (any Error)? in
            do {
                try await brain.end(session: session)
            } catch {
                do {
                    try await brain.end(session: session)
                } catch {
                    return error
                }
            }
            return nil
        }
        guard let failure = await telling.value, let problem = BrainProblem.classify(failure) else { return }
        lastError = LoopProblem(
            code: "end_not_told", say: "The brain was not told that the session ended.", tone: problem.tone,
            at: clock.now())
    }

    /// Runs one whole session from a recogniser and the glasses: starts the session, starts the listening,
    /// hands everything that arrives to the loop, and returns when the session has ended. The recogniser is
    /// stopped then, also when it was still starting.
    ///
    /// This is all the wiring an app needs. An app that wants to do it differently calls `start`, `heard`,
    /// `audio`, `glasses` and `end` itself.
    ///
    /// The brain and the recogniser start side by side. The "listening" tone comes when both are ready.
    /// `run` waits for neither: it returns as soon as the session has ended, also when the brain has not
    /// answered its start yet.
    ///
    /// The source keeps its stream open for the whole session, through its own restarts. When it cannot start,
    /// or gives up later, the wearer hears the error tone and one sentence; the taps and the button still work.
    public func run(hearing: any TranscriptSource, glasses: (any GlassesEvents)? = nil) async {
        guard !ending else { return }
        let changes = snapshots()
        // Set here, before anything else can reach the loop: a pause that is already waiting in the glasses'
        // events is then not dropped.
        let fresh = markBegun()
        hearingPending = true
        let vocabulary = settings.recogniserVocabulary
        let starting = Task { [weak self] in
            if fresh { await self?.finishStarting() }
        }
        let listening = Task { [weak self] in
            do {
                let texts = try await hearing.start(vocabulary: vocabulary)
                // The session ended while the recogniser was starting. `run` stopped it then, before it had
                // started; now that it has, it is stopped again.
                guard !Task.isCancelled else {
                    await hearing.stop()
                    return
                }
                await self?.hearingBegan()
                let levels = await hearing.audioLevels()
                let loudness = Task { [weak self] in
                    guard let levels else { return }
                    for await level in levels { await self?.audio(level) }
                }
                for await text in texts { await self?.heard(text) }
                loudness.cancel()
                // The stream ended and nobody asked for that: the source gave up.
                if !Task.isCancelled { await self?.hearingFailed() }
            } catch {
                await self?.hearingFailed()
            }
        }
        let watching = Task { [weak self] in
            guard let glasses else { return }
            for await event in glasses.events() { await self?.glasses(event) }
        }
        for await _ in changes {}  // ends when the session does
        starting.cancel()
        listening.cancel()
        watching.cancel()
        await hearing.stop()
    }

    /// The recogniser that `run` started is listening.
    private func hearingBegan() async {
        hearingPending = false
        guard toneOwed, !ending, hold == nil else { return }
        toneOwed = false
        await tones.play(.listening)
    }

    private func hearingFailed() async {
        hearingPending = false
        guard !ending else { return }
        let problem = BrainProblem(
            kind: .other, code: "hearing_failed", tone: .error,
            say: "I cannot hear you. Check the hearing set-up in the app.")
        guard ready, hold == nil else {
            // Not ready yet, or paused: said when the session is ready, in place of the "listening" tone.
            deaf = problem
            lastError = LoopProblem(code: problem.code, say: problem.say, tone: problem.tone, at: clock.now())
            publish()
            return
        }
        toneOwed = false
        await announce(problem)
    }

    /// Returns when no answer is on its way any more. For tests, and for a screen that waits.
    public func settle() async {
        while let task = answerTask { await task.value }
    }

    /// What the Session screen shows, now.
    public var snapshot: LoopSnapshot {
        LoopSnapshot(
            state: state, sessionID: sessionID, lastHeard: lastHeard, lastQuestion: lastQuestion,
            lastAnswer: lastAnswer.isEmpty ? nil : lastAnswer.joined(separator: " "), walk: walk,
            stepText: stepSentences.isEmpty ? nil : stepSentences.joined(separator: " "), lastError: lastError,
            timings: timings, picture: picture, brain: brainInfo, brainReachable: brainReachable, turns: turns)
    }

    /// The snapshot now, and again on every change, until the session ends.
    public func snapshots() -> AsyncStream<LoopSnapshot> {
        let (stream, continuation) = AsyncStream.makeStream(of: LoopSnapshot.self, bufferingPolicy: .bufferingNewest(64))
        continuation.yield(snapshot)
        guard state != .ended else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        watchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forget(id) }
        }
        return stream
    }

    // MARK: - What was said

    private var isListening: Bool { begun && ready && !ending && hold == nil }

    private func context() -> ParserContext {
        var context = ParserContext()
        switch state {
        case .speaking: context.activity = .speaking
        case .working: context.activity = .working
        default: context.activity = .idle
        }
        context.walkActive = walk.isActive
        context.expect = walk.expect
        context.replyUntil = replyUntil
        context.followUpUntil = followUpUntil
        context.speechEndedAt = speechEndedAt
        context.spokenWords = spokenWords
        context.spokenSequence = spokenOrder
        context.hasAnswer = !lastAnswer.isEmpty
        return context
    }

    private func act(on intent: VoiceIntent) async {
        guard isListening else { return }
        switch intent {
        case .wake:
            // The wearer has started to speak to the guide. An answer that has not begun gives way.
            if state == .working {
                await quiet(to: .hearing, .wake)
            } else if state == .idle {
                state = .hearing
                publish()
            }
        case .discarded:
            if state == .hearing {
                state = .idle
                publish()
            }
            // Nothing came after the key word. The answer that gave way to it is spoken after all.
            await speakUnsaid()
        case .question(let text), .guide(let text), .followUp(let text):
            let read = settings.photoOnRequest && Phrases.asksToRead(Words.words(text))
            await begin(Turn(kind: .question, text: text, picture: true, fullPhoto: read), byHand: false)
        case .reply(let text):
            await begin(Turn(kind: .reply, text: text, picture: true), byHand: false)
        case .command(let command):
            await act(on: command, byHand: false)
        }
    }

    /// The picture rule is here: a fresh picture goes with a question, "look", "next" and a reply; not with
    /// "go back", "where was I", "tell me more", "leave this walk" or "say that again".
    private func act(on command: VoiceCommand, byHand: Bool) async {
        switch command {
        case .next:
            await begin(Turn(kind: .command, command: .next, text: "next", picture: true), byHand: byHand)
        case .look:
            await begin(Turn(kind: .command, command: .look, text: "look", picture: true), byHand: byHand)
        case .back:
            await begin(Turn(kind: .command, command: .back, text: "go back", picture: false), byHand: byHand)
        case .whereWasI:
            await begin(
                Turn(kind: .command, command: .where, text: "where was I", picture: false, placeFromMemory: true),
                byHand: byHand)
        case .more:
            await begin(
                Turn(kind: .command, command: .more, text: "tell me more", detail: .long, picture: false),
                byHand: byHand)
        case .leave:
            await begin(Turn(kind: .command, command: .leave, text: "leave this walk", picture: false), byHand: byHand)
        case .again:
            await sayAgain()
        case .stop:
            if state == .speaking || state == .working {
                await quiet(to: .idle, .stopped)
            } else {
                // Also an answer that gave way to the key word and is still arriving: it stays unspoken.
                silence(.stopped)
                if state == .hearing {
                    state = .idle
                    publish()
                }
            }
        case .goodbye:
            await end()
        }
    }

    // MARK: - An answer

    /// Makes this the newest thing in flight. Whatever was in flight before gives way.
    ///
    /// One thing does not give way: an answer that waits to be spoken, has arrived in full and moved the
    /// walkthrough. The brain has counted that step, so dropping it would move the walkthrough on unheard.
    /// Its sentences become `owed`, and are spoken before what comes next.
    private func supersede() -> Int {
        generation += 1
        answerTask?.cancel()  // closes the connection to the brain, which cancels the old answer there
        answerTask = nil
        if parking, unsaidMoved { owed += unsaid }
        active = true
        mute = nil
        spoke = false
        parking = false
        unsaid = []
        unsaidIsAnswer = true
        unsaidMoved = false
        if state == .speaking { speechEndedAt = clock.now() }
        followUpUntil = nil
        return generation
    }

    /// The newest answer may not speak, for this reason.
    private func silence(_ reason: Mute) {
        switch reason {
        case .stopped:
            if active { mute = .stopped }
            parking = false
            unsaid = []
            // A step that is still owed is stopped with it: it must not be spoken later, in front of another answer.
            owed = []
        case .wake, .hold:
            // An answer the wearer stopped stays stopped.
            guard active, mute != .stopped else { return }
            mute = reason
            if !spoke { parking = true }
        }
    }

    private func begin(_ turn: Turn, byHand: Bool) async {
        let gen = supersede()
        let now = clock.now()
        timings = TurnTimings()
        timings.wordsEndedAt = byHand ? now : (parser.wordsEndedAt ?? now)
        timings.acceptedAt = now
        lastQuestion = turn.text
        lastError = nil
        state = .working
        publish()
        await speech.stopSpeaking()
        guard gen == generation else { return }
        await tones.play(.heard)
        guard gen == generation else { return }
        answerTask = Task { await self.run(turn, gen) }
    }

    private func run(_ turn: Turn, _ gen: Int) async {
        await sayOwed(gen)
        await ask(turn, gen)
        closeTurn(gen)
    }

    /// Speaks the step that this turn took the place of, before the turn's own answer.
    ///
    /// When it may not speak now (a pause, or the key word again), the step stays owed: it is spoken after the
    /// pause, or before the next answer.
    private func sayOwed(_ gen: Int) async {
        guard gen == generation, !owed.isEmpty, mute == nil, hold == nil, !ending else { return }
        let sentences = owed
        owed = []
        for sentence in sentences {
            await say(sentence, gen)
            guard gen == generation else { return }
        }
        // It has been given to the voice: it counts now. Of this turn's own answer, nothing has been spoken yet.
        turns += 1
        if mute == nil { spoke = false }
    }

    private func closeTurn(_ gen: Int) {
        guard gen == generation else { return }
        answerTask = nil
        active = false
    }

    private func ask(_ turn: Turn, _ gen: Int) async {
        // Paused, or out of reach, since the words were taken: no picture is taken and nothing is sent, so
        // nothing has moved. The wearer says it again after the "listening" tone.
        guard hold == nil else { return }

        // The picture.
        var image: Data?
        if turn.picture {
            let began = clock.now()
            let result = await takePicture(fullPhoto: turn.fullPhoto)
            guard gen == generation, hold == nil else { return }
            timings.pictureSeconds = clock.now() - began
            switch result {
            case .success(let data):
                image = data
                picture = .attached(bytes: data.count)
            case .failure(let error):
                picture = .missing(Self.describe(error))
            }
        } else {
            picture = .notWanted
        }

        // The brain did not answer /start when the session began: try again now.
        if !brainStarted {
            do {
                brainInfo = try await brain.start(session: sessionID, resume: WalkPlace(walk))
                brainStarted = true
            } catch {
                guard gen == generation, let problem = BrainProblem.classify(error) else { return }
                await finish(turn, gen, sentences: [], problem: problem, moved: false)
                return
            }
            guard gen == generation, hold == nil else { return }
        }

        var request = AskRequest(
            session: sessionID, text: turn.text, kind: turn.kind, command: turn.command, image: image,
            detail: turn.detail, resume: WalkPlace(walk))
        let placeBefore = WalkPlace(walk)
        var sentences: [String] = []
        var problem: BrainProblem?
        var attempt = 0
        while true {
            attempt += 1
            var chunker = SentenceChunker()
            var restarted: BrainErrorEvent?
            var interrupted = false
            do {
                reading: for try await event in brain.ask(request) {
                    guard gen == generation else { return }
                    brainReachable = true
                    switch event {
                    case .meta(let place):
                        setWalk(place)
                    case .working:
                        if mute == nil { await tones.play(.working) }
                    case .text(let piece):
                        if timings.firstTextSeconds == nil, let accepted = timings.acceptedAt {
                            timings.firstTextSeconds = clock.now() - accepted
                        }
                        for sentence in chunker.push(piece) {
                            sentences.append(sentence)
                            await say(sentence, gen)
                        }
                    case .done(let done):
                        timings.brainFirstTextMs = done.firstTextMs
                        timings.brainTotalMs = done.totalMs
                        interrupted = done.interrupted
                        break reading
                    case .error(let failure):
                        if failure.code == BrainErrorEvent.brainRestarted {
                            restarted = failure
                        } else {
                            problem = BrainProblem(event: failure)
                        }
                        break reading
                    }
                    guard gen == generation else { return }
                }
            } catch {
                guard gen == generation, let found = BrainProblem.classify(error) else { return }
                problem = found
            }
            guard gen == generation else { return }
            for sentence in chunker.flush() {
                sentences.append(sentence)
                await say(sentence, gen)
            }
            guard gen == generation else { return }
            if let restarted {
                // The brain lost the conversation and began a new one. Carry on: ask once more, unless part
                // of an answer was already spoken.
                if sentences.isEmpty, attempt == 1 {
                    if mute == nil { await tones.play(.working) }
                    guard gen == generation else { return }
                    if WalkPlace(walk) != placeBefore {
                        // The step had already moved when the answer was lost. Asking the same again would
                        // move it twice: ask where the wearer is now.
                        request = AskRequest(
                            session: sessionID, text: "where was I", kind: .command, command: .where,
                            resume: WalkPlace(walk))
                    } else {
                        request.resume = WalkPlace(walk)
                    }
                    continue
                }
                problem = BrainProblem(event: restarted)
            }
            if problem == nil, interrupted {
                // The brain ended the answer before it was complete, and this loop did not ask it to (an answer
                // this loop replaced never gets here). It was stopped, or another session took its place.
                problem = BrainProblem(kind: .cutOff, code: "cut_off", tone: .connectionLost, say: "The answer was cut off.")
            }
            if problem == nil, sentences.isEmpty, mute == nil {
                // An answer with no words in it. Silence after the "heard" tone would leave the wearer guessing.
                problem = BrainProblem(kind: .other, code: "no_answer", tone: .error, say: "I have no answer to that. Ask again.")
            }
            break
        }
        await finish(turn, gen, sentences: sentences, problem: problem, moved: WalkPlace(walk) != placeBefore)
    }

    /// - Parameter moved: the answer's state names another walkthrough or step than there was before it.
    private func finish(_ turn: Turn, _ gen: Int, sentences: [String], problem: BrainProblem?, moved: Bool) async {
        var fromMemory: [String] = []
        if let problem {
            lastError = LoopProblem(code: problem.code, say: problem.say, tone: problem.tone, at: clock.now())
            if problem.isConnection { brainReachable = false }
            if mute != .stopped {
                // The tone only when the sentence can be spoken now. One that has to wait for the end of a
                // pause is spoken then, without it.
                if mute == nil {
                    await tones.play(problem.tone)
                    guard gen == generation else { return }
                }
                await say(problem.say, gen)
                guard gen == generation else { return }
                // "Where was I" can still be answered: the loop knows the step and what was said for it.
                if turn.placeFromMemory, problem.isConnection, sentences.isEmpty {
                    for sentence in placeFromMemory() {
                        fromMemory.append(sentence)
                        await say(sentence, gen)
                        guard gen == generation else { return }
                    }
                }
            }
        }
        let completed = mute == nil ? await speech.waitUntilIdle() : false
        guard gen == generation else { return }

        let now = clock.now()
        let answer = sentences + fromMemory
        if !answer.isEmpty { lastAnswer = answer }
        if problem == nil {
            rememberStep(sentences, for: turn)
            replyUntil = walk.expect == .none ? nil : now + settings.replySeconds
        }
        if mute == nil {
            if state == .speaking { speechEndedAt = now }
            if state == .speaking || state == .working { state = .idle }
            followUpUntil = completed && problem == nil && !sentences.isEmpty ? now + settings.followUpSeconds : nil
        }
        if let accepted = timings.acceptedAt { timings.totalSeconds = now - accepted }
        // An answer that is waiting to be spoken is counted when it has been (`speakUnsaid`). A failure is
        // counted now: what waits is the sentence about it, and that is no answer to follow up on.
        if parking, problem == nil {
            unsaidIsAnswer = true
            unsaidMoved = moved
        } else {
            if parking { unsaidIsAnswer = false }
            turns += 1
        }
        publish()
    }

    /// Speaks one sentence of the newest answer, or keeps it for later when the answer may not speak now
    /// and nothing of it has been heard yet.
    private func say(_ sentence: String, _ gen: Int) async {
        guard gen == generation, !ending else { return }
        guard mute == nil, hold == nil else {
            if parking { unsaid.append(sentence) }
            return
        }
        await voice(sentence)
    }

    private func voice(_ sentence: String) async {
        if state != .speaking {
            state = .speaking
            spokenWords = []
            spokenOrder = []
            if timings.answerStartSeconds == nil, let ended = timings.wordsEndedAt {
                timings.answerStartSeconds = clock.now() - ended
            }
            publish()
        }
        spoke = true
        let words = Words.words(sentence)
        spokenWords.formUnion(words)
        spokenOrder += words
        await speech.speak(sentence)
    }

    /// Speaks what a pause, or the key word with nothing after it, kept the newest answer from saying.
    ///
    /// An answer of which nothing was heard is spoken whole. One that was cut short in the middle is not
    /// spoken again: the wearer heard it begin, and has "say that again" and "where was I".
    private func speakUnsaid() async {
        guard parking, hold == nil, !ending, state != .hearing else { return }
        // A step that is still owed from before comes first.
        unsaid = owed + unsaid
        owed = []
        var sentences: [String] = []
        if active {
            // The answer is still arriving. Catch up, in order. What arrives meanwhile waits its turn in
            // `unsaid`, because the answer stays silenced until this is done.
            let gen = generation
            while !unsaid.isEmpty {
                await voice(unsaid.removeFirst())
                guard gen == generation, hold == nil, !ending else { return }
            }
            parking = false
            mute = nil
            // Still arriving: it goes on by itself from here.
            guard !active else { return }
            // It ended meanwhile. What is left to do is to wait for the voice, below.
        } else {
            sentences = unsaid
            parking = false
            unsaid = []
            guard !sentences.isEmpty else { return }
        }
        let isAnswer = unsaidIsAnswer
        let next = supersede()
        answerTask = Task { await self.speakFromMemory(sentences, next, afterAnswer: isAnswer) }
    }

    /// Stops the voice. The answer on its way is still read to its end, silently, so that the place in a
    /// walkthrough and "say that again" stay right.
    private func quiet(to next: LoopState, _ reason: Mute) async {
        silence(reason)
        if state == .speaking { speechEndedAt = clock.now() }
        state = next
        followUpUntil = nil
        publish()
        await speech.stopSpeaking()
    }

    /// "Say that again": the last answer, from the phone's memory. Nothing is sent.
    private func sayAgain() async {
        guard !lastAnswer.isEmpty else {
            if state == .hearing { state = .idle }
            publish()
            await tones.play(.error)
            return
        }
        let gen = supersede()
        // A step that is still owed is said here, once: it is the last answer, or what came just before it.
        let sentences = owed.suffix(lastAnswer.count) == lastAnswer[...] ? owed : owed + lastAnswer
        owed = []
        let now = clock.now()
        timings = TurnTimings()
        timings.wordsEndedAt = parser.wordsEndedAt ?? now
        timings.acceptedAt = now
        picture = .notWanted
        state = .working
        publish()
        await speech.stopSpeaking()
        guard gen == generation else { return }
        await tones.play(.heard)
        guard gen == generation else { return }
        answerTask = Task { await self.speakFromMemory(sentences, gen, afterAnswer: true) }
    }

    /// Plays a problem's tone and speaks its sentence, outside any answer.
    private func announce(_ problem: BrainProblem) async {
        lastError = LoopProblem(code: problem.code, say: problem.say, tone: problem.tone, at: clock.now())
        if problem.isConnection { brainReachable = false }
        let gen = supersede()
        publish()
        await tones.play(problem.tone)
        guard gen == generation else { return }
        answerTask = Task { await self.speakFromMemory([problem.say], gen, afterAnswer: false) }
    }

    private func speakFromMemory(_ sentences: [String], _ gen: Int, afterAnswer: Bool) async {
        for sentence in sentences {
            await say(sentence, gen)
            guard gen == generation else { return }
        }
        let completed = mute == nil ? await speech.waitUntilIdle() : false
        guard gen == generation else { return }
        let now = clock.now()
        if mute == nil {
            if state == .speaking { speechEndedAt = now }
            if state == .speaking || state == .working { state = .idle }
            followUpUntil = completed && afterAnswer ? now + settings.followUpSeconds : nil
        }
        if parking {
            // Paused before it could be spoken: it waits in `unsaid`, and is counted when it has been spoken.
            unsaidIsAnswer = afterAnswer
        } else if afterAnswer {
            // The guide's question was asked again: the reply window opens again.
            if walk.expect != .none { replyUntil = now + settings.replySeconds }
            if let accepted = timings.acceptedAt { timings.totalSeconds = now - accepted }
            turns += 1
        }
        closeTurn(gen)
        publish()
    }

    // MARK: - The walkthrough

    private func setWalk(_ place: WalkState) {
        walk = place
        if !place.isActive {
            stepPlace = nil
            stepSentences = []
        }
        publish()
    }

    /// Keeps the words of the current step, for "where was I" when the brain cannot be reached.
    private func rememberStep(_ sentences: [String], for turn: Turn) {
        guard let place = WalkPlace(walk), !sentences.isEmpty else { return }
        // An answer that gives the step names it: "Step 3 of 34". Keep from that sentence on.
        let name = "step \(place.step) "
        let opening = sentences.firstIndex { ($0.lowercased() + " ").contains(name) }
        let givesTheStep = opening != nil && turn.command != .more && turn.command != .where && turn.command != .look
        if place != stepPlace || givesTheStep {
            stepPlace = place
            stepSentences = Array(sentences[(opening ?? 0)...])
        }
    }

    private func placeFromMemory() -> [String] {
        guard walk.isActive else { return [] }
        let heading = "You are on step \(walk.step) of \(walk.total)."
        guard stepPlace == WalkPlace(walk), let first = stepSentences.first else { return [heading] }
        let step = Array(stepSentences.prefix(2))
        return (first.lowercased() + " ").contains("step \(walk.step) ") ? step : [heading] + step
    }

    // MARK: - The glasses

    private func suspend(_ kind: Hold) async {
        guard begun, hold != kind else { return }
        hold = kind
        parser.reset()
        silence(.hold)
        if state == .speaking { speechEndedAt = clock.now() }
        state = kind == .paused ? .paused : .connectionLost
        followUpUntil = nil
        publish()
        await speech.stopSpeaking()
        // The six tones have none for "paused". The wearer still has to hear that the guide stopped
        // listening, so a pause sounds like a lost connection.
        await tones.play(.connectionLost)
    }

    private func comeBack() async {
        hold = nil
        guard ready else {
            state = .starting
            publish()
            return
        }
        state = .idle
        publish()
        // What is wrong with the brain, when the pause came before the wearer could be told; the "listening"
        // tone otherwise.
        let problem = unannounced
        unannounced = nil
        await greet(problem)
        // Then what the pause kept the newest answer from saying.
        await speakUnsaid()
    }

    // MARK: - Small things

    private func takePicture(fullPhoto: Bool) async -> Result<Data, PictureError> {
        let request = PictureRequest(way: settings.pictureWay, fullPhoto: fullPhoto, maxSide: settings.maxPictureSide)
        let pictures = self.pictures
        let limit = fullPhoto ? settings.photoWaitSeconds : settings.pictureWaitSeconds
        return await firstResult(within: limit, on: clock, otherwise: .failure(PictureError.timedOut)) {
            () async -> Result<Data, PictureError> in
            do {
                let data = try await pictures.latestPicture(request)
                return data.isEmpty ? .failure(.failed("the picture was empty")) : .success(data)
            } catch let error as PictureError {
                return .failure(error)
            } catch {
                return .failure(.failed(String(describing: error)))
            }
        }
    }

    private static func describe(_ error: PictureError) -> String {
        switch error {
        case .notReady: return "the camera has given no picture yet"
        case .stale(let seconds): return "the newest picture is \(Int(seconds.rounded())) seconds old"
        case .cameraOff: return "the camera is off"
        case .timedOut: return "the picture took too long"
        case .failed(let why): return why
        }
    }

    private func startTicking() {
        guard let tickSeconds, tickTask == nil else { return }
        let clock = self.clock
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(seconds: tickSeconds) } catch { return }
                // A loop that was dropped without `end()` takes its ticking with it.
                guard let self else { return }
                await self.tick()
            }
        }
    }

    private func publish() {
        let now = snapshot
        guard now != published else { return }
        published = now
        for watcher in watchers.values { watcher.yield(now) }
    }

    private func forget(_ id: UUID) {
        watchers[id] = nil
    }
}
