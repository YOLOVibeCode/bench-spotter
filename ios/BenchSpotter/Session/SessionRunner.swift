import Foundation
import Observation
import SpotterCore
import UIKit

/// Why a session did not start, or what is wrong with one that runs. `say` is one sentence for the ear and
/// the screen; `detail` is what the system said, for the screen only.
struct SessionProblem: Sendable, Equatable {
    var code: String
    var say: String
    var detail: String?

    static let notPaired = SessionProblem(
        code: "not_paired", say: "The phone is not paired with the brain yet. Paste the pairing link in the app's settings.")
    static let needsScreen = SessionProblem(
        code: "needs_screen",
        say: "The headset set-up can only start with the app open on the phone. Open the app, or choose another hearing set-up.")
    static let headsetNotConnected = SessionProblem(
        code: "headset_not_connected",
        say: "The glasses are not connected as a headset. Check Bluetooth, or choose another hearing set-up.")

    init(code: String, say: String, detail: String? = nil) {
        self.code = code
        self.say = say
        self.detail = detail
    }

    init(_ problem: GlassesProblem) {
        self.init(code: problem.code, say: problem.say, detail: problem.detail)
    }

    init(_ problem: AudioProblem) {
        self.init(code: problem.code, say: problem.say, detail: problem.detail)
    }
}

/// The pieces a session is made of. The real ones by default; a test puts its own in.
struct SessionParts: Sendable {
    /// The phone's sound: the audio session, the engine, the tones.
    var audio: @Sendable (AllSettings) -> any SessionAudio = { _ in AudioIO() }
    /// The voice.
    var speech: @MainActor @Sendable (AllSettings) -> any SpeechOutput = { Speaker(settings: $0) }
    var tones: @Sendable (any SessionAudio) -> any TonePlaying = { EngineTones(audio: $0) }
    /// The brain client for a pairing.
    var brain: @Sendable (PairingLink, SpotterSettings) -> any BrainClient = {
        HTTPBrainClient(pairing: $0, timeouts: $1.brainTimeouts)
    }
    /// The recogniser. `nil` builds the one the plan names.
    var hearing: (@Sendable (SessionPlan, AllSettings) -> any TranscriptSource)?
    /// Asks the owner for the phone's microphone. Only the "headset" set-up does.
    var microphoneAllowed: @Sendable () async -> Bool = { await AudioIO.requestMicrophone() }
    /// True while the app is on screen.
    var isOnScreen: @MainActor @Sendable () -> Bool = { UIApplication.shared.applicationState == .active }
    /// "The network is there" (true) and "gone" (false). `nil` watches the phone's real network.
    var reachability: (@Sendable (TimeInterval) -> AsyncStream<Bool>)?

    init() {}
}

/// Runs a session: builds the pieces the settings ask for, starts them in the right order, hands them to
/// SpotterCore's `VoiceLoop`, and takes them down again when the session ends.
///
/// It lives for the whole run of the app, outside any screen, so a session goes on with the phone locked.
///
/// **Starting.** By a tap on Start, or by "Hey Meta, start Bench Spotter" (`listenForVoiceStart`). The order
/// is the plan's (`SessionPlan`): for the "headset" set-up the phone's sound is set up and its voice route
/// settled before the camera starts. The brain is told to get ready while the glasses start, so the first
/// question is not the one that waits for the notes to be read. When a start fails, the wearer hears the
/// error tone and one sentence.
///
/// **While it runs.** Everything that can make the session wait goes through one `SessionGate`: a tap on
/// the temple, glasses out of reach, no network, a call that takes the phone's sound. The loop hears
/// "connection lost" or "paused" once, and "listening" again when every reason is gone. The walkthrough and
/// the brain's conversation are kept across all of these.
///
/// **Ending.** Stop on the screen, "goodbye", tap and hold, or folding the glasses. The loop tells the brain
/// and forgets the session; the runner then stops the glasses and the sound.
@MainActor
@Observable
final class SessionRunner {
    enum Phase: String, Sendable {
        case off, starting, running, stopping
    }

    /// Which brain a session talks to.
    enum BrainChoice: Sendable {
        /// The one the phone is paired with.
        case paired
        /// The stand-in on the phone, for the First run checks. No network, no Claude.
        case standIn
    }

    /// What the glasses' touch pad and button sent. Numbers only.
    struct Touches: Sendable, Equatable {
        var doubleTaps = 0
        var shortPresses = 0
        var holds = 0
        var doublePresses = 0
        var voiceStarts = 0
        var pauses = 0
    }

    // What the screens show.
    private(set) var phase = Phase.off
    /// The loop's newest state. `nil` before the first session.
    private(set) var snapshot: LoopSnapshot?
    /// Why the last start failed.
    private(set) var problem: SessionProblem?
    /// The newest thing the glasses complained about while a session ran. It follows the link's status: it is
    /// gone again when the part that complained says the problem is over.
    private(set) var glassesProblem: GlassesProblem?
    /// The iPhone's recogniser stopped while a session ran.
    private(set) var hearingProblem: SessionProblem?
    private(set) var plan: SessionPlan?
    private(set) var route: AudioRoute?
    /// Why the session is waiting, when it is.
    private(set) var waiting: [SessionGate.Reason] = []
    private(set) var network: PathSnapshot?
    /// The recogniser that took the job: "glasses", "speech", "dictation" or "legacy".
    private(set) var recogniser: String?
    /// Why the recognisers that were tried first did not start.
    private(set) var recogniserRefusals: [String] = []
    /// The steps of the last start, each with the seconds it was done at.
    private(set) var trace: [String] = []
    private(set) var brainChoice = BrainChoice.paired
    private(set) var touches = Touches()
    /// How many sessions were started since the app was opened.
    private(set) var sessions = 0

    /// Counts what the recogniser sends.
    @ObservationIgnored let meter = HearingMeter()
    @ObservationIgnored let link: GlassesLink

    @ObservationIgnored private let pairing: PairingStore
    @ObservationIgnored private let settings: @MainActor () -> AllSettings
    @ObservationIgnored private let parts: SessionParts

    private struct Running {
        var id: Int
        var loop: VoiceLoop
        var gate: SessionGate
        var audio: any SessionAudio
        var speech: CountingSpeech
        var tones: any TonePlaying
        var plan: SessionPlan
        var tasks: [Task<Void, Never>]
        var run: Task<Void, Never>?
        var watcher: PathWatcher?
    }

    /// Called when a session has ended and everything is down. Whoever showed something from the session
    /// drops it then.
    @ObservationIgnored var whenEnded: (@MainActor () -> Void)?

    @ObservationIgnored private var current: Running?
    @ObservationIgnored private var stopAsked = false
    @ObservationIgnored private var voiceStarts: Task<Void, Never>?
    @ObservationIgnored private var lastProblemTone = ContinuousClock.now - .seconds(60)

    init(
        link: GlassesLink, pairing: PairingStore, settings: @escaping @MainActor () -> AllSettings,
        parts: SessionParts = SessionParts()
    ) {
        self.link = link
        self.pairing = pairing
        self.settings = settings
        self.parts = parts
    }

    var isRunning: Bool { phase == .running }

    /// The loop of the session that runs, for the checks of the First run screen.
    var loop: VoiceLoop? { current?.loop }

    /// Numbers about the session's sound.
    var audioFacts: AudioFacts? { current?.audio.facts }

    /// How often the session's voice spoke and was cut short.
    var speechCounts: CountingSpeech.Counts { current?.speech.counts ?? CountingSpeech.Counts() }

    /// Plays one tone in the running session. The First run screen uses it to say "this check is over".
    func signal(_ tone: Tone) async {
        await current?.tones.play(tone)
    }

    // MARK: - Starting by voice

    /// Listens, for as long as the app runs, for "Hey Meta, start Bench Spotter". With no session running it
    /// starts one. The request itself was answered already, by `VoiceStart`.
    func listenForVoiceStart() {
        guard voiceStarts == nil else { return }
        let events = link.events()
        voiceStarts = Task { [weak self] in
            for await event in events where event == .voiceStart {
                guard let self else { return }
                self.touches.voiceStarts += 1
                if self.phase == .off { await self.start() }
            }
        }
    }

    // MARK: - Start

    /// Starts a session. Returns when it runs, or when it could not start (`problem` then says why).
    func start(brain choice: BrainChoice = .paired) async {
        guard phase == .off else { return }
        phase = .starting
        problem = nil
        glassesProblem = nil
        hearingProblem = nil
        snapshot = nil
        recogniser = nil
        recogniserRefusals = []
        waiting = []
        trace = []
        stopAsked = false
        brainChoice = choice
        meter.clear()
        sessions += 1
        let id = sessions
        let began = ContinuousClock.now
        func done(_ step: SessionPlan.Step) {
            let passed = began.duration(to: .now).components
            let seconds = Double(passed.seconds) + Double(passed.attoseconds) / 1e18
            trace.append("\(step.rawValue) \(String(format: "%.1f", seconds)) s")
        }

        let all = settings()
        let plan = SessionPlan(all)
        self.plan = plan
        let link = self.link

        // The brain.
        let inner: any BrainClient
        switch choice {
        case .standIn:
            inner = StandInBrain()
        case .paired:
            guard let pairing = pairing.load() else {
                await fail(.notPaired, all)
                return
            }
            inner = parts.brain(pairing, all.spotter)
        }
        let brain = WarmBrain(inner)
        let sessionID = UUID().uuidString.lowercased()

        // The phone's sound. The microphone can be opened only while the app is on screen.
        if plan.needsForeground, !parts.isOnScreen() {
            await fail(.needsScreen, all)
            return
        }
        if plan.steps.contains(.microphonePermission) {
            guard await parts.microphoneAllowed() else {
                await fail(SessionProblem(AudioProblem.microphoneNotAllowed), all)
                return
            }
            done(.microphonePermission)
        }
        let audio = parts.audio(all)
        // Listen to the sound and to the glasses from before they start, so that nothing they report is missed.
        let audioEvents = audio.events()
        let problems = link.problems()
        do throws(AudioProblem) {
            route = try await audio.start(plan.audioMode, options: plan.audioOptions)
        } catch {
            await fail(SessionProblem(error), all)
            return
        }
        done(.sound)
        if plan.needsBluetoothMicrophone {
            // The voice route has to be settled before the camera starts.
            let settled = await waitUntil(seconds: all.voice.headsetRouteWaitSeconds) { audio.facts.route.inputIsBluetooth }
            guard settled else {
                await fail(.headsetNotConnected, all, audio: audio)
                return
            }
            route = audio.facts.route
            done(.voiceRoute)
        }
        let speech = CountingSpeech(parts.speech(all))
        let tones = parts.tones(audio)

        // The glasses.
        let gate = SessionGate()
        var tasks: [Task<Void, Never>] = []
        let glassesEvents = link.events()
        tasks.append(
            Task { [weak self] in
                for await event in glassesEvents {
                    gate.take(event)
                    self?.count(event)
                }
            })
        // Stop was pressed while the sound was being set up. Nothing more is started: not the brain, and not
        // the glasses with their camera.
        guard !stopAsked else {
            for task in tasks { task.cancel() }
            await audio.stop()
            route = nil
            phase = .off
            return
        }
        brain.warm(session: sessionID)
        done(.brainWarmUp)
        do throws(GlassesProblem) {
            try await link.start(plan.glasses)
        } catch {
            for task in tasks { task.cancel() }
            // The wearer is told first. What the brain was told to begin is ended afterwards, by itself: its
            // answer to `/start` may be a minute away.
            Task { await brain.cool() }
            if stopAsked {
                // Stop was pressed while the glasses were starting. That is not a failure.
                await audio.stop()
                route = nil
                phase = .off
            } else {
                await fail(SessionProblem(error), all, audio: audio, speech: speech)
            }
            return
        }
        done(.glasses)
        guard !stopAsked else {
            for task in tasks { task.cancel() }
            // The glasses and the sound first; the brain afterwards, as above.
            await link.stop()
            await audio.stop()
            Task { await brain.cool() }
            route = nil
            phase = .off
            return
        }

        // The listening and the loop.
        let source =
            parts.hearing?(plan, all)
            ?? plan.makeHearing(settings: all, link: link, microphone: audio.microphone) { [weak self] what in
                Task { await self?.recogniserStopped(what, in: id) }
            }
        let hearing = MeteredSource(inner: source, meter: meter)
        let loop = VoiceLoop(
            settings: all.spotter, brain: brain, speech: speech, tones: tones, pictures: GlassesPictures(link: link),
            clock: SystemClock(), sessionID: sessionID)

        tasks.append(
            Task { [weak self] in
                for await now in await loop.snapshots() { self?.snapshot = now }
            })
        tasks.append(
            Task { [weak self] in
                for await reasons in gate.reasonChanges() { self?.waiting = reasons.sorted() }
            })
        tasks.append(
            Task { [weak self] in
                for await event in audioEvents { self?.took(event, in: id) }
            })
        tasks.append(
            Task { [weak self] in
                for await problem in problems { await self?.took(problem, in: id) }
            })
        tasks.append(
            Task { [weak self] in
                // The red line on the Session screen. One stream brings a problem and takes it away again, in
                // the order in which that happened.
                for await status in await link.statuses() { self?.show(status.problem, in: id) }
            })
        var watcher: PathWatcher?
        if all.voice.watchNetwork {
            let reachable: AsyncStream<Bool>
            if let made = parts.reachability {
                reachable = made(all.voice.networkLostSeconds)
            } else {
                let real = PathWatcher()
                real.start()
                watcher = real
                reachable = real.reachability(lostSeconds: all.voice.networkLostSeconds)
                let changes = real.changesStream()
                network = real.snapshot
                tasks.append(
                    Task { [weak self] in
                        for await change in changes { self?.network = change }
                    })
            }
            tasks.append(
                Task {
                    for await usable in reachable { gate.set(.noNetwork, !usable) }
                })
        }
        if let first = source as? FirstThatStarts {
            tasks.append(
                Task { [weak self] in
                    // The listening starts inside the loop, once the brain is ready. Look until it has.
                    await waitUntil(seconds: all.spotter.brainStartSeconds + 30) {
                        let chosen = await first.chosen
                        let refusals = await first.refusals
                        return chosen != nil || refusals.count == first.names.count
                    }
                    let chosen = await first.chosen
                    let refusals = await first.refusals
                    guard !Task.isCancelled else { return }
                    self?.recogniser = chosen
                    self?.recogniserRefusals = refusals
                })
        }

        current = Running(
            id: id, loop: loop, gate: gate, audio: audio, speech: speech, tones: tones, plan: plan, tasks: tasks, run: nil,
            watcher: watcher)
        phase = .running
        done(.loop)
        current?.run = Task { [weak self] in
            await loop.run(hearing: hearing, glasses: gate)
            await self?.finished(id)
        }
    }

    // MARK: - Stop

    /// Ends the session. Returns when everything is down.
    func stop() async {
        switch phase {
        case .off, .stopping:
            return
        case .starting:
            // `start` looks at this once the glasses are up, and takes everything down again.
            stopAsked = true
            await link.stop()
        case .running:
            guard let running = current else { return }
            // The loop plays the "ended" tone and is over for the wearer at once. `run` returns then, also when
            // the brain has not answered its start or its end, and the glasses and the sound go down.
            await running.loop.end()
            await running.run?.value
            // Done by the run task already. Here for a run that could not get to it.
            await finished(running.id)
        }
    }

    /// The loop has ended: by Stop, "goodbye", tap and hold, or folded glasses.
    private func finished(_ id: Int) async {
        guard let running = current, running.id == id else { return }
        phase = .stopping
        current = nil
        for task in running.tasks { task.cancel() }
        running.gate.close()
        running.watcher?.stop()
        snapshot = await running.loop.snapshot
        await link.stop()
        await running.audio.stop()
        // Nothing of the session is kept (R9).
        meter.clear()
        waiting = []
        recogniser = nil
        route = nil
        network = nil
        phase = .off
        whenEnded?()
    }

    // MARK: - Typing in place of speaking

    /// Hands words to the loop as if they had been heard. For trying the app with no speech.
    ///
    /// - Parameter withKeyWord: true puts the key word in front, which makes a question of it. False leaves
    ///   the words as they are, for "next", "yes" and the like.
    func say(_ words: String, withKeyWord: Bool) async {
        guard let running = current else { return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let keyWord = settings().spotter.keyWord
        let heard = withKeyWord ? "\(keyWord) \(text)" : text
        await running.loop.heard(HeardText(heard, isFinal: true, confidence: nil, time: SystemClock().now()))
    }

    // MARK: - What happens while it runs

    private func count(_ event: GlassesEvent) {
        switch event {
        case .doubleTap: touches.doubleTaps += 1
        case .captureButton(.short): touches.shortPresses += 1
        case .captureButton(.hold): touches.holds += 1
        case .captureButton(.double): touches.doublePresses += 1
        case .sessionPaused: touches.pauses += 1
        default: break
        }
    }

    private func took(_ event: AudioEvent, in id: Int) {
        guard let running = current, running.id == id else { return }
        func followRoute(_ now: AudioRoute) {
            route = now
            if running.plan.needsBluetoothMicrophone { running.gate.set(.headsetGone, !now.inputIsBluetooth) }
        }
        switch event {
        case .routeChanged(let now), .restarted(let now):
            followRoute(now)
        case .interrupted:
            // The loop is told to wait, and stops the voice.
            running.gate.set(.soundTaken, true)
        case .resumed(let now):
            followRoute(now)
            running.gate.set(.soundTaken, false)
        case .rebuilt(let now):
            // The system's sound service was restarted: the old voice is dead.
            (running.speech.inner as? Speaker)?.rebuild()
            followRoute(now)
            running.gate.set(.soundTaken, false)
        case .failed:
            break
        }
    }

    /// The glasses complained in the middle of a session. The wearer hears the error tone, not more often
    /// than every ten seconds; the sentence is on the screen (`show`). Nothing is spoken: the loop owns the
    /// voice.
    private func took(_ problem: GlassesProblem, in id: Int) async {
        guard let running = current, running.id == id else { return }
        switch problem {
        case .tooHot, .batteryLow, .cameraFailed, .sessionFailed, .cameraNotAllowed, .microphoneNotAllowed, .speechUnavailable,
            .localNetworkNotAllowed:
            await errorTone(in: running)
        default:
            break
        }
    }

    /// What the link's status says is wrong with the glasses now. It is there from the moment the glasses
    /// complain, and `nil` again when the problem is over: a recogniser that could not start listens again.
    private func show(_ problem: GlassesProblem?, in id: Int) {
        guard current?.id == id, glassesProblem != problem else { return }
        glassesProblem = problem
    }

    private func errorTone(in running: Running) async {
        guard lastProblemTone.duration(to: .now) > .seconds(10) else { return }
        lastProblemTone = .now
        await running.tones.play(.error)
    }

    /// The iPhone's recogniser stopped in the middle of a session and is being started again. The wearer
    /// hears the error tone, as for a problem of the glasses; the sentence is on the Session screen.
    /// `what` is what the system said, for the screen only.
    func recogniserStopped(_ what: String, in id: Int) async {
        guard let running = current, running.id == id else { return }
        hearingProblem = SessionProblem(
            code: "recogniser_stopped", say: "The iPhone's speech recognition stopped. The app is starting it again.",
            detail: what)
        await errorTone(in: running)
    }

    // MARK: - A start that failed

    /// Says why, with the error tone and one sentence, and leaves everything switched off.
    private func fail(
        _ problem: SessionProblem, _ all: AllSettings, audio given: (any SessionAudio)? = nil, speech: (any SpeechOutput)? = nil
    ) async {
        self.problem = problem
        trace.append("failed: \(problem.code)")
        // The sentence is spoken with the sound set up for playing only, whatever the session wanted.
        var sound = given
        if let audio = sound, audio.facts.mode != .playback {
            await audio.stop()
            sound = nil
        }
        if sound == nil {
            let fresh = parts.audio(all)
            if (try? await fresh.start(.playback, options: AudioOptions(all.voice))) != nil { sound = fresh }
        }
        if let sound {
            let voice = speech ?? parts.speech(all)
            await sound.play(.error)
            await voice.speak(problem.say)
            _ = await voice.waitUntilIdle()
            await sound.stop()
        }
        route = nil
        phase = .off
    }
}
