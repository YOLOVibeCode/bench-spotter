import Foundation
import SpotterCore
import SpotterCoreTesting
import Synchronization
import XCTest

@testable import BenchSpotter

/// The phone's sound, with no sound: it writes down what it was asked to do ("audio:start:headset",
/// "tone:heard", "audio:stop") and reports whatever a test tells it to.
final class SilentAudio: SessionAudio {
    private struct State: Sendable {
        var facts = AudioFacts()
        var route: AudioRoute
        var failure: AudioProblem?
    }

    private let recorder: EventRecorder
    private let state: Mutex<State>
    private let hub = Broadcast<AudioEvent>()
    private let whenStarting: (@Sendable () async -> Void)?

    /// The route a headset gives: a Bluetooth microphone and the same device as the speaker.
    static let headsetRoute = AudioRoute(
        input: "BluetoothHFP", output: "BluetoothHFP", sampleRate: 16000, inputIsBluetooth: true, outputIsBluetooth: true)
    /// The phone by itself.
    static let phoneRoute = AudioRoute(input: "MicrophoneBuiltIn", output: "Speaker", sampleRate: 48000)

    /// - Parameter whenStarting: runs at the start of `start`, before the sound is "up".
    init(recorder: EventRecorder, route: AudioRoute = SilentAudio.phoneRoute, whenStarting: (@Sendable () async -> Void)? = nil) {
        self.recorder = recorder
        state = Mutex(State(route: route))
        self.whenStarting = whenStarting
    }

    /// The next `start` fails with this.
    func failNextStart(_ problem: AudioProblem) {
        state.withLock { $0.failure = problem }
    }

    /// What the sound system "reports".
    func send(_ event: AudioEvent) {
        state.withLock { state in
            switch event {
            case .routeChanged(let route), .resumed(let route), .restarted(let route), .rebuilt(let route):
                state.route = route
                state.facts.route = route
            default: break
            }
        }
        hub.send(event)
    }

    func start(_ mode: AudioMode, options: AudioOptions) async throws(AudioProblem) -> AudioRoute {
        await whenStarting?()
        recorder.add("audio:start:\(mode.rawValue)")
        let (failure, route) = state.withLock { state -> (AudioProblem?, AudioRoute) in
            let failure = state.failure
            state.failure = nil
            if failure == nil {
                state.facts = AudioFacts()
                state.facts.mode = mode
                state.facts.running = true
                state.facts.route = state.route
                state.facts.silencePlaying = options.silenceKeepsAwake
            }
            return (failure, state.route)
        }
        if let failure { throw failure }
        return route
    }

    func stop() async {
        recorder.add("audio:stop")
        state.withLock { $0.facts.running = false }
        hub.finish()
    }

    func events() -> AsyncStream<AudioEvent> {
        hub.stream()
    }

    func play(_ tone: Tone) async {
        recorder.add("tone:\(tone.rawValue)")
        state.withLock { $0.facts.tonesPlayed += 1 }
    }

    var facts: AudioFacts {
        state.withLock { $0.facts }
    }

    var microphone: AudioFeed {
        AudioFeed(name: "microphone", buffers: { AsyncStream { $0.finish() } }, levels: { AsyncStream { $0.finish() } })
    }
}

/// A wait that ran out.
struct NotReached: Error {}

/// A brain whose `/start` does not answer until the test lets it, as a Mac that is asleep or out of reach
/// does not. Everything else goes to the brain behind it.
final class SlowStartBrain: BrainClient {
    private let inner: any BrainClient
    private let recorder: EventRecorder
    private let state = Mutex<(open: Bool, waiting: [CheckedContinuation<Void, Never>])>((false, []))

    init(_ inner: any BrainClient, recorder: EventRecorder) {
        self.inner = inner
        self.recorder = recorder
    }

    /// The brain answers its start now.
    func release() {
        let waiting = state.withLock { state in
            state.open = true
            let waiting = state.waiting
            state.waiting = []
            return waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func start(session: String, resume: WalkPlace?) async throws -> BrainStart {
        recorder.add("brain:start-asked")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let open = state.withLock { state in
                if state.open { return true }
                state.waiting.append(continuation)
                return false
            }
            if open { continuation.resume() }
        }
        return try await inner.start(session: session, resume: resume)
    }

    func ask(_ request: AskRequest) -> AsyncThrowingStream<BrainEvent, any Error> { inner.ask(request) }
    func end(session: String) async throws { try await inner.end(session: session) }
    func health() async throws -> BrainHealth { try await inner.health() }
}

/// A session runner with nothing real behind it but the glasses layer: SpotterCore's made-up brain, a voice
/// and tones that only write down what they were asked, sound that is silent, and a network a test switches
/// on and off. In front of it are the simulated glasses of `GlassesTestCase`.
@MainActor
final class RunnerRig {
    let recorder = EventRecorder()
    let brain: WalkBrain
    let speech: FakeSpeech
    let store: SettingsStore
    let pairing: PairingStore
    let network = Broadcast<Bool>()
    let hearing: FakeTranscriptSource
    /// With `slowBrain`: the brain's `/start` waits until `slowStart.release()`.
    let slowStart: SlowStartBrain
    /// Runs while the phone's sound is being set up, before the glasses are started. A test puts in what
    /// the owner does in that moment.
    let whenSoundStarts = Slot<@Sendable () async -> Void>()
    private(set) var runner: SessionRunner!
    private let audioBox = Slot<SilentAudio>()
    private let defaultsName = "benchspotter.tests.\(UUID().uuidString)"

    /// - Parameters:
    ///   - route: what the phone's sound "is" for this rig.
    ///   - fakeHearing: true puts a made-up recogniser in place of the plan's (for the set-ups whose real
    ///     recogniser does not run in a simulator).
    ///   - paired: false leaves the phone unpaired.
    ///   - realBrain: the pairing of a brain that is running. The made-up brain is then not used.
    ///   - slowBrain: true makes the made-up brain's `/start` wait for `slowStart.release()`.
    init(
        link: GlassesLink, route: AudioRoute = SilentAudio.phoneRoute, fakeHearing: Bool = false, paired: Bool = true,
        onScreen: Bool = true, microphoneAllowed: Bool = true, realBrain: PairingLink? = nil, slowBrain: Bool = false,
        configure: (inout AllSettings) -> Void = { _ in }
    ) throws {
        let recorder = self.recorder
        brain = WalkBrain(recorder: recorder)
        slowStart = SlowStartBrain(brain, recorder: recorder)
        speech = FakeSpeech(recorder: recorder)
        hearing = FakeTranscriptSource(recorder: recorder, hasAudio: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        store = SettingsStore(defaults: defaults)
        // The loop's waits, cut short: the tests "speak" in finished sentences and nothing speaks back aloud.
        store.all.spotter.endSilenceAfterFinal = 0.3
        store.all.spotter.endSilenceAudio = 0.3
        store.all.spotter.keyWordHoldSeconds = 0.2
        store.all.spotter.ownVoiceTailSeconds = 0.1
        store.all.spotter.ownVoiceMatchSeconds = 0.1
        store.all.voice.networkLostSeconds = 0
        store.all.voice.headsetRouteWaitSeconds = 0.5
        configure(&store.all)
        pairing = PairingStore(service: defaultsName)
        if let realBrain {
            // A brain that really runs: the repository's fake one, started for this test.
            try pairing.save(realBrain)
        } else if paired {
            // Made up for the tests. There is no such brain, and nothing is sent to it.
            try pairing.save(PairingLink(url: URL(string: "http://brain.example:8791")!, token: "test-token-\(UUID().uuidString)"))
        }

        var parts = SessionParts()
        let brain = self.brain
        let speech = self.speech
        let network = self.network
        let hearing = self.hearing
        let box = audioBox
        let glassesLink = link
        let soundHook = whenSoundStarts
        parts.audio = { _ in
            let audio = SilentAudio(recorder: recorder, route: route) {
                // Where the glasses were when the sound was set up: the "headset" order depends on it.
                recorder.add("glasses-when-sound-started:\(await glassesLink.status.session.rawValue)")
                await soundHook.value?()
            }
            box.put(audio)
            return audio
        }
        parts.speech = { _ in speech }
        // With a real brain the runner makes its own client from the pairing, as the app does.
        let made: any BrainClient = slowBrain ? slowStart : brain
        if realBrain == nil { parts.brain = { _, _ in made } }
        parts.microphoneAllowed = { microphoneAllowed }
        parts.isOnScreen = { onScreen }
        parts.reachability = { _ in network.stream() }
        if fakeHearing { parts.hearing = { _, _ in hearing } }
        let store = self.store
        runner = SessionRunner(link: link, pairing: pairing, settings: { store.all }, parts: parts)
    }

    /// The sound the runner made last.
    var sound: SilentAudio? {
        audioBox.value
    }

    func cleanUp() async {
        await runner.stop()
        slowStart.release()  // nothing is left waiting for a brain that never answers
        pairing.clear()
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }

    /// Waits until the loop's state fits. When it does not, the failure says what the session had done last.
    func reach(
        timeout: TimeInterval = 5, _ what: String = "", file: StaticString = #filePath, line: UInt = #line,
        _ fits: @escaping @MainActor @Sendable (LoopSnapshot) -> Bool
    ) async throws {
        let runner = self.runner!
        let reached = await waitUntil(seconds: timeout) {
            await MainActor.run { runner.snapshot.map(fits) ?? false }
        }
        guard reached else {
            let now = runner.snapshot
            XCTFail(
                "\(what) The loop is \(now?.state.rawValue ?? "nil") after \(now?.turns ?? 0) answers; runner \(runner.phase.rawValue); waiting \(runner.waiting); last written down: \(recorder.events.suffix(8))",
                file: file, line: line)
            throw NotReached()
        }
    }

    /// The wearer does not speak in the same instant the guide stops. Right after its own voice the loop
    /// takes nothing that comes without the key word.
    func breath() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }
}
