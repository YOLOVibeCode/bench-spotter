import SpotterCore
import SpotterCoreTesting
import XCTest

@testable import BenchSpotter

/// The whole way from the glasses to the brain and back, with nothing real at either end: simulated glasses
/// in front, SpotterCore's made-up brain behind, and a voice and tones that only write down what they were
/// asked to do. In between is the real thing: `GlassesLink`, `GlassesPictures`, `GlassesSpeechSource` and
/// SpotterCore's `VoiceLoop`.
final class LoopTests: GlassesTestCase {

    /// The loop's waits, cut short: the tests "speak" in finished sentences and nothing speaks back aloud.
    private var settings: SpotterSettings {
        var settings = SpotterSettings()
        settings.endSilenceAfterFinal = 0.3
        settings.keyWordHoldSeconds = 0.2
        settings.ownVoiceTailSeconds = 0.1
        settings.ownVoiceMatchSeconds = 0.1
        return settings
    }

    /// The wearer does not speak in the same instant the guide stops. Right after its own voice the loop
    /// takes nothing that comes without the key word.
    private func breath() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    /// Waits until the loop's snapshot fits. When it does not, the failure says where the test was and what
    /// the loop had done last.
    private func reach(
        _ loop: VoiceLoop, _ recorder: EventRecorder, timeout: TimeInterval = 5, file: StaticString = #filePath,
        line: UInt = #line, _ fits: @escaping @Sendable (LoopSnapshot) -> Bool
    ) async throws {
        do {
            try await loop.wait(timeout: timeout, until: fits)
        } catch {
            XCTFail("\(error) Last written down: \(recorder.events.suffix(6))", file: file, line: line)
            throw error
        }
    }

    func testAWalkthroughFromTheGlassesToTheBrainAndBack() async throws {
        let recorder = EventRecorder()
        let brain = WalkBrain(recorder: recorder)
        let loop = VoiceLoop(
            settings: settings, brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
            pictures: GlassesPictures(link: link), clock: SystemClock(), sessionID: "glasses-test")
        let hearing = GlassesSpeechSource(link: link, restartSeconds: settings.hearingRestartSeconds)

        try await link.start(GlassesSessionOptions(settings: settings))
        let link = self.link!
        let running = Task { await loop.run(hearing: hearing, glasses: link) }
        try await reach(loop, recorder) { $0.state == .idle }
        let listening = await glassesListen()
        XCTAssertTrue(listening)
        // The first frame takes about a second.
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }

        // "Okay Spotter, guide me through the power path."
        glasses.say("Okay Spotter guide me through the power path", final: true, confidence: 0.9)
        try await reach(loop, recorder) { $0.turns == 1 && $0.state == .idle }
        var now = await loop.snapshot
        XCTAssertEqual(now.walk.walk, "lamp-power-path")
        XCTAssertEqual(now.walk.step, 1)
        XCTAssertTrue(now.lastAnswer?.hasPrefix("Step 1 of 4.") ?? false, "answer: \(now.lastAnswer ?? "none")")

        // The picture that reached the brain is the one the glasses showed.
        let first = try XCTUnwrap(brain.asks.first)
        XCTAssertEqual(first.kind, .question)
        let sent = try XCTUnwrap(first.image, "the question went to the brain without a picture")
        let seen = try XCTUnwrap(PictureCheck(sent))
        XCTAssertLessThanOrEqual(seen.longSide, settings.maxPictureSide)
        XCTAssertTrue(seen.showsTheBench)
        XCTAssertEqual(seen.kind, .feed)
        let text = try await seen.readText()
        XCTAssertTrue(text.contains("STEP 3"), "the text in the picture reads \(text)")

        // A double tap is "next" in a walkthrough. A fresh picture goes with it.
        await status("the taps and the button are on") { $0.inputsActive }
        glasses.doubleTap()
        try await reach(loop, recorder) { $0.turns == 2 && $0.state == .idle }
        now = await loop.snapshot
        XCTAssertEqual(now.walk.step, 2)
        XCTAssertEqual(brain.asks.last?.command, .next)
        XCTAssertEqual(brain.asks.last?.image.flatMap { PictureCheck($0) }?.kind, .feed)

        // "Next" by voice needs no key word in a walkthrough.
        try await breath()
        glasses.say("next", final: true)
        try await reach(loop, recorder) { $0.turns == 3 && $0.state == .idle }
        now = await loop.snapshot
        XCTAssertEqual(now.walk.step, 3)

        // An accidental tap on the temple: the guide stops listening, and says so with a tone.
        glasses.tapTemple()
        try await reach(loop, recorder) { $0.state == .paused }
        glasses.tapTemple()
        try await reach(loop, recorder) { $0.state == .idle }
        await glassesListen()

        // The glasses drop out of reach and come back. The walkthrough is where it was.
        glasses.switchOff()
        try await reach(loop, recorder) { $0.state == .connectionLost }
        glasses.switchOn()
        try await reach(loop, recorder, timeout: 10) { $0.state == .idle }
        await glassesListen()
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }
        try await breath()
        glasses.say("where was I", final: true)
        try await reach(loop, recorder) { $0.turns == 4 && $0.state == .idle }
        now = await loop.snapshot
        XCTAssertEqual(now.walk.step, 3, "the walkthrough lost its place")
        XCTAssertEqual(now.sessionID, "glasses-test")
        XCTAssertEqual(brain.starts, 1, "the brain's conversation must be the same one all along")

        // Tap and hold ends the session: the loop ends the brain's conversation.
        glasses.tapAndHoldTemple()
        await running.value
        let end = await loop.snapshot
        XCTAssertEqual(end.state, .ended)
        XCTAssertEqual(brain.ends, 1)

        let said = recorder.events
        report("loop: \(said.count) things written down; tones \(said.filter { $0.hasPrefix("tone:") })")
        XCTAssertEqual(said.first, "brain:start")
        XCTAssertEqual(said.filter { $0 == "tone:listening" }.count, 3, "at the start, after the pause, after coming back")
        XCTAssertEqual(said.filter { $0 == "tone:connectionLost" }.count, 2, "for the pause and for the lost connection")
        XCTAssertEqual(said.filter { $0 == "tone:ended" }.count, 1)
        XCTAssertEqual(said.last, "brain:end")
        let stopped = await glassesListen(false, within: 3)
        XCTAssertTrue(stopped, "the loop stops the listening when the session ends")
    }

    func testAQuestionGoesWithoutAPictureWhenThereIsNone() async throws {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder)
        let loop = VoiceLoop(
            settings: settings, brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
            pictures: GlassesPictures(link: link), clock: SystemClock())
        let hearing = GlassesSpeechSource(link: link)
        // A session that keeps no frames (as the "still" picture way asks for), and a loop that wants one:
        // there is no picture to be had, however long the camera has been running.
        try await link.start(GlassesSessionOptions(decodeFrames: false))
        let link = self.link!
        let running = Task { await loop.run(hearing: hearing, glasses: link) }
        try await reach(loop, recorder) { $0.state == .idle }
        await glassesListen()

        // Honest: the question goes without a picture, and the loop says why.
        glasses.say("Okay Spotter what is this connector for", final: true)
        try await reach(loop, recorder) { $0.turns == 1 && $0.state == .idle }
        let ask = try XCTUnwrap(brain.asks.first)
        let now = await loop.snapshot
        report("no picture: \(now.picture)")
        XCTAssertNil(ask.image, "a picture went with the question although there was none to take")
        XCTAssertEqual(now.picture, .missing("this session does not decode frames"))
        XCTAssertEqual(now.lastAnswer, "Fake answer.", "the question is still asked and answered")
        await loop.end()
        await running.value
    }
}
