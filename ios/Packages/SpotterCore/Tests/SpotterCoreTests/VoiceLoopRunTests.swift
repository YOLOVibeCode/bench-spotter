import Foundation
import SpotterCoreTesting
import Synchronization
import Testing
@testable import SpotterCore

/// `run` is the whole wiring: a recogniser and the glasses on one side, the loop on the other. These tests
/// use the real clock, with the waits made short.
@Suite("Whole sessions: run, from a recogniser and the glasses")
struct RunSessions {
    private struct Bench {
        let recorder = EventRecorder()
        let brain: WalkBrain
        let hearing: FakeTranscriptSource
        let glasses = FakeGlasses()
        let clock = SystemClock()
        let loop: VoiceLoop

        init(hasAudio: Bool = false) {
            var settings = SpotterSettings()
            settings.endSilenceAfterFinal = 0.05
            settings.endSilenceAudio = 0.05
            settings.ownVoiceTailSeconds = 0.02
            settings.keyWordHoldSeconds = 0.05
            brain = WalkBrain(recorder: recorder)
            hearing = FakeTranscriptSource(recorder: recorder, hasAudio: hasAudio)
            loop = VoiceLoop(
                settings: settings, brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
                pictures: FakePictures(recorder: recorder), clock: clock, tickSeconds: 0.01)
        }

        func hear(_ text: String) {
            hearing.hear(HeardText(text, isFinal: true, time: clock.now()))
        }

        var said: [String] { recorder.events.filter { $0.hasPrefix("say:") } }
    }

    @Test("a session from start to goodbye, spoken and tapped")
    func wholeSession() async throws {
        let bench = Bench()
        let session = Task { await bench.loop.run(hearing: bench.hearing, glasses: bench.glasses) }
        try await bench.loop.wait { _ in bench.recorder.events.contains("hearing:start") }
        try await bench.loop.wait { $0.state == .idle }
        #expect(bench.hearing.vocabulary.contains("Okay Spotter"))

        bench.hear("Okay Spotter, guide me through the power path.")
        try await bench.loop.wait { $0.turns == 1 && $0.state == .idle }
        #expect(bench.said.first == "say:Step 1 of 4. The plug.")

        try await Task.sleep(for: .milliseconds(40))  // past the short time after its own voice
        bench.hear("Next.")
        try await bench.loop.wait { $0.turns == 2 && $0.state == .idle }
        #expect(await bench.loop.snapshot.walk.step == 2)

        bench.glasses.send(.doubleTap)  // "next", by hand
        try await bench.loop.wait { $0.turns == 3 && $0.state == .idle }
        #expect(await bench.loop.snapshot.walk.step == 3)

        bench.hear("Okay Spotter, goodbye.")
        await session.value  // run returns when the session has ended
        #expect(await bench.loop.snapshot.state == .ended)
        // The recogniser is stopped as soon as the tone has played; the brain is told at the same time.
        try await bench.loop.wait { _ in bench.brain.ends == 1 }
        #expect(Set(bench.recorder.events.suffix(3)) == ["tone:ended", "brain:end", "hearing:stop"])
        #expect(bench.recorder.events.suffix(3).first == "tone:ended")
        #expect(bench.brain.asks.count == 3)
    }

    @Test("the listening tone comes when the recogniser listens, not before")
    func toneWaitsForTheRecogniser() async throws {
        let bench = Bench()
        let slow = SlowSource(recorder: bench.recorder, startSeconds: 0.2)
        let session = Task { await bench.loop.run(hearing: slow, glasses: bench.glasses) }
        // The brain is ready long before the recogniser. Taps work from then on; the tone waits.
        try await bench.loop.wait { $0.state == .idle }
        #expect(!bench.recorder.events.contains("tone:listening"))
        try await bench.loop.wait { _ in bench.recorder.events.contains("tone:listening") }
        #expect(bench.recorder.events == ["brain:start", "hearing:start-begins", "hearing:started", "tone:listening"]
            || bench.recorder.events == ["hearing:start-begins", "brain:start", "hearing:started", "tone:listening"])
        await bench.loop.end()
        await session.value
    }

    @Test("the session ends while the recogniser is still starting: it is stopped once it has started")
    func endedWhileTheRecogniserStarts() async throws {
        let bench = Bench()
        let slow = SlowSource(recorder: bench.recorder, startSeconds: 0.3)
        let session = Task { await bench.loop.run(hearing: slow, glasses: bench.glasses) }
        try await bench.loop.wait { _ in bench.recorder.events.contains("hearing:start-begins") }
        try await bench.loop.wait { $0.state == .idle }
        bench.glasses.send(.sessionStopped)  // folded, or tap and hold
        await session.value
        #expect(!bench.recorder.events.contains("hearing:started"), "the test wants the end to come first")
        try await bench.loop.wait { _ in bench.recorder.events.contains("hearing:started") }
        try await bench.loop.wait { _ in !slow.isRunning }
        #expect(bench.recorder.events.last == "hearing:stop")
        #expect(!bench.recorder.events.contains("tone:listening"), "nothing listened, so nothing said so")
    }

    @Test("the recogniser gives up in the middle of a session: the wearer is told, and the taps still work")
    func recogniserGivesUp() async throws {
        let bench = Bench()
        let source = SlowSource(recorder: bench.recorder, startSeconds: 0)
        let session = Task { await bench.loop.run(hearing: source, glasses: bench.glasses) }
        try await bench.loop.wait { _ in bench.recorder.events.contains("tone:listening") }
        source.giveUp()
        try await bench.loop.wait { $0.lastError?.code == "hearing_failed" && $0.state == .idle }
        try await bench.loop.wait { _ in !bench.said.isEmpty }
        #expect(bench.recorder.events.contains("tone:error"))
        #expect(bench.said == ["say:I cannot hear you. Check the hearing set-up in the app."])
        bench.glasses.send(.doubleTap)
        try await bench.loop.wait { _ in bench.brain.asks.count == 1 }
        await bench.loop.settle()
        await bench.loop.end()
        await session.value
        // A session that ends in the usual way is not a recogniser that gave up.
        #expect(bench.recorder.events.filter { $0 == "tone:error" }.count == 1)
    }

    @Test("Stop while the brain has not answered its start: run returns at once, and nothing is left listening")
    func endedWhileTheBrainStarts() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder, holdStart: true)
        let hearing = FakeTranscriptSource(recorder: recorder)
        let glasses = FakeGlasses()
        let loop = VoiceLoop(
            brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
            pictures: FakePictures(recorder: recorder), tickSeconds: 0.01)
        let session = Task { await loop.run(hearing: hearing, glasses: glasses) }
        try await loop.wait { _ in recorder.events.contains("brain:start-begins") && recorder.events.contains("hearing:start") }
        #expect(await loop.snapshot.state == .starting)

        let began = ContinuousClock.now
        await loop.end()
        await session.value  // the brain's start is still unanswered
        #expect(began.duration(to: .now) < .seconds(2))
        #expect(await loop.snapshot.state == .ended)
        #expect(recorder.events.contains("hearing:stop"))
        let before = recorder.events

        // The brain answers its start at last. Nothing more happens: no tone, no recogniser.
        brain.startDoor.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(recorder.events.filter { $0 != "brain:start" } == before)
        #expect(!recorder.events.contains("tone:listening"))
        #expect(recorder.events.filter { $0 == "hearing:start" }.count == 1)
    }

    @Test("folded glasses while the brain has not answered its start: the session ends then, not a minute later")
    func stoppedAtTheGlassesWhileTheBrainStarts() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder, holdStart: true)
        let glasses = FakeGlasses()
        let loop = VoiceLoop(
            brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
            pictures: FakePictures(recorder: recorder), tickSeconds: 0.01)
        let session = Task { await loop.run(hearing: FakeTranscriptSource(recorder: recorder), glasses: glasses) }
        try await loop.wait { _ in recorder.events.contains("brain:start-begins") }
        glasses.send(.sessionStopped)
        await session.value
        #expect(await loop.snapshot.state == .ended)
        #expect(recorder.events.contains("tone:ended"))
        brain.startDoor.open()
    }

    @Test("the recogniser is stopped when the ended tone has played, not when the brain has been told")
    func recogniserStopsBeforeTheBrainIsTold() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder, endSeconds: 0.5)
        let hearing = FakeTranscriptSource(recorder: recorder)
        let loop = VoiceLoop(
            brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
            pictures: FakePictures(recorder: recorder), tickSeconds: 0.01)
        let session = Task { await loop.run(hearing: hearing, glasses: nil) }
        try await loop.wait { _ in recorder.events.contains("tone:listening") }
        let ending = Task { await loop.end() }
        await session.value
        // `run` is back, the recogniser is stopped, and the brain is still being told.
        #expect(await loop.snapshot.state == .ended)
        #expect(recorder.events.contains("hearing:stop"))
        #expect(!recorder.events.contains("brain:end"))
        await ending.value
        let events = recorder.events
        #expect(events.last == "brain:end")
        let stopped = try #require(events.firstIndex(of: "hearing:stop"))
        let told = try #require(events.firstIndex(of: "brain:end"))
        #expect(stopped < told)
        #expect(await loop.snapshot.lastError == nil)
    }

    @Test("a brain that cannot be told that the session ended: tried twice, and the loop says so")
    func theBrainCannotBeToldTheEnd() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder, endFailure: URLError(.cannotConnectToHost))
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        _ = recorder.take()
        await rig.loop.end()
        #expect(recorder.take() == ["tone:ended", "brain:end-begins", "brain:end-fails", "brain:end-begins", "brain:end-fails"])
        let now = await rig.loop.snapshot
        #expect(now.state == .ended)
        #expect(now.lastError?.code == "end_not_told")
    }

    /// What a small server saw of the calls that end a session: for each `/end`, whether the phone had hung
    /// up before the answer.
    private final class EndCalls: Sendable {
        private let hungUp = Mutex<[Bool]>([])
        var all: [Bool] { hungUp.withLock { $0 } }
        func add(_ gone: Bool) { hungUp.withLock { $0.append(gone) } }
    }

    @Test(
        "goodbye, or folded glasses, with a brain over HTTP: the call that tells the brain is not given up when run returns",
        arguments: ["goodbye", "folded"])
    func theBrainIsToldWhenTheSessionEndsByItself(_ how: String) async throws {
        let ends = EndCalls()
        let server = try await MiniServer { request, peer in
            if request.path == "/end" {
                // A brain on another computer takes a moment to answer. Does the phone wait for it?
                ends.add(await peer.waitForClose(seconds: 0.3))
            }
            await peer.respond(status: 200, json: #"{"brain":"fake","model":"fake"}"#)
        }
        defer { server.stop() }
        let bench = Bench()
        let brain = HTTPBrainClient(
            baseURL: server.baseURL, token: "test-token", timeouts: BrainTimeouts(start: 5, silence: 5, answer: 20, quick: 5))
        var settings = SpotterSettings()
        settings.endSilenceAfterFinal = 0.05
        settings.keyWordHoldSeconds = 0.05
        let loop = VoiceLoop(
            settings: settings, brain: brain, speech: FakeSpeech(recorder: bench.recorder),
            tones: FakeTones(recorder: bench.recorder), pictures: FakePictures(recorder: bench.recorder), tickSeconds: 0.01)
        let session = Task { await loop.run(hearing: bench.hearing, glasses: bench.glasses) }
        try await loop.wait { _ in bench.recorder.events.contains("tone:listening") }
        if how == "goodbye" {
            bench.hear("Okay Spotter, goodbye.")
        } else {
            bench.glasses.send(.sessionStopped)
        }
        await session.value
        #expect(await loop.snapshot.state == .ended)
        let deadline = ContinuousClock.now + .seconds(3)
        while ends.all.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(ends.all == [false], "the phone hung up on /end, or never sent it: \(ends.all)")
        #expect(server.requests.map(\.path) == ["/start", "/end"])
    }

    @Test("a loop that is dropped without end() takes its ticking with it")
    func droppedLoopStopsTicking() async throws {
        let clock = CountingClock()
        var loop: VoiceLoop? = VoiceLoop(
            brain: FakeBrain(), speech: FakeSpeech(), tones: FakeTones(), pictures: FakePictures(), clock: clock,
            tickSeconds: 0.01)
        await loop?.start()
        weak var dropped = loop
        loop = nil
        try await Task.sleep(for: .milliseconds(100))
        #expect(dropped == nil)
        let before = clock.sleeps
        try await Task.sleep(for: .milliseconds(300))
        #expect(clock.sleeps == before, "the tick task is still asleep and awake, \(clock.sleeps - before) times since the loop went")
    }

    @Test("the microphone's levels reach the loop: a question is not cut while the wearer still talks")
    func withAudio() async throws {
        let bench = Bench(hasAudio: true)
        let session = Task { await bench.loop.run(hearing: bench.hearing, glasses: nil) }
        try await bench.loop.wait { $0.state == .idle }
        try await bench.loop.wait { _ in bench.recorder.events.contains("hearing:start") }

        // The wearer talks for 300 ms more after the first piece of text was finished.
        let talking = Task {
            for _ in 0..<30 {
                bench.hearing.level(AudioLevel(db: -20, time: bench.clock.now()))
                try await Task.sleep(for: .milliseconds(10))
            }
            for _ in 0..<40 {
                bench.hearing.level(AudioLevel(db: -65, time: bench.clock.now()))
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        bench.hear("Okay Spotter, I want to see how the power gets there.")
        try await Task.sleep(for: .milliseconds(150))
        #expect(bench.brain.asks.isEmpty)  // 150 ms of "silence" in the text, far more than the 50 ms setting
        bench.hear("Guide me through the path.")
        try await bench.loop.wait { $0.turns == 1 }
        #expect(bench.brain.asks.first?.text == "I want to see how the power gets there. Guide me through the path.")
        try await talking.value
        await bench.loop.end()
        await session.value
    }

    @Test("the session is stopped at the glasses: run returns")
    func stoppedAtTheGlasses() async throws {
        let bench = Bench()
        let session = Task { await bench.loop.run(hearing: bench.hearing, glasses: bench.glasses) }
        try await bench.loop.wait { $0.state == .idle }
        bench.glasses.send(.sessionStopped)
        await session.value
        #expect(bench.recorder.events.contains("hearing:stop"))
        // The brain is told in a task of its own, which may still be on its way when `run` returns.
        try await bench.loop.wait { _ in bench.brain.ends == 1 }
    }

    @Test("the recogniser cannot start: the wearer is told, and the taps still work")
    func hearingFails() async throws {
        struct Deaf: TranscriptSource {
            struct NoMicrophone: Error {}
            func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> { throw NoMicrophone() }
            func stop() async {}
        }
        let bench = Bench()
        let session = Task { await bench.loop.run(hearing: Deaf(), glasses: bench.glasses) }
        try await bench.loop.wait { $0.lastError?.code == "hearing_failed" && $0.state == .idle }
        try await bench.loop.wait { _ in !bench.said.isEmpty }  // the tone and the sentence come after the error shows
        #expect(bench.recorder.events.contains("tone:error"))
        #expect(bench.said == ["say:I cannot hear you. Check the hearing set-up in the app."])
        bench.glasses.send(.doubleTap)
        try await bench.loop.wait { _ in bench.brain.asks.count == 1 }
        #expect(bench.brain.asks.first?.command == .look)
        await bench.loop.settle()
        await bench.loop.end()
        await session.value
    }
}
