import SpotterCore
import SpotterCoreTesting
import XCTest

@testable import BenchSpotter

/// The session runner, from end to end inside the app: simulated glasses in front, SpotterCore's made-up
/// brain behind, a voice and tones that only write down what they were asked to do. In between is the real
/// thing: `SessionRunner`, `SessionGate`, `GlassesLink`, `GlassesPictures`, the glasses' recogniser and
/// SpotterCore's `VoiceLoop`.
final class RunnerTests: GlassesTestCase {
    private var rig: RunnerRig!

    override func tearDown() async throws {
        await rig?.cleanUp()
        rig = nil
        try await super.tearDown()
    }

    private func firstFrame() async {
        let link = self.link!
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }
    }

    // MARK: - The whole scripted walkthrough

    func testAScriptedWalkthroughFromStartToFoldedGlasses() async throws {
        rig = try RunnerRig(link: link)
        let runner = rig.runner!
        let brain = rig.brain

        await runner.start()
        XCTAssertEqual(runner.phase, .running, "the session did not start: \(runner.problem?.say ?? "no problem given")")
        XCTAssertNil(runner.problem)
        try await rig.reach("The session should be listening.") { $0.state == .idle }
        let listening = await glassesListen()
        XCTAssertTrue(listening, "the glasses' recogniser is not listening")
        await firstFrame()
        XCTAssertEqual(runner.plan?.steps, [.sound, .brainWarmUp, .glasses, .loop])
        XCTAssertEqual(rig.recorder.events.first, "glasses-when-sound-started:off")
        let recogniser = await waitUntil(seconds: 5) { await runner.recogniser == "glasses" }
        XCTAssertTrue(recogniser, "the runner did not say which recogniser listens: \(runner.recogniser ?? "none")")

        // 1. A question after the key word. A fresh picture goes with it.
        glasses.say("Okay Spotter what is this part", final: true, confidence: 0.9)
        try await rig.reach("The question should have been answered.") { $0.turns == 1 && $0.state == .idle }
        let question = try XCTUnwrap(brain.asks.first)
        XCTAssertEqual(question.kind, .question)
        XCTAssertEqual(question.text, "what is this part")
        let sent = try XCTUnwrap(question.image, "the question went to the brain without a picture")
        let seen = try XCTUnwrap(PictureCheck(sent))
        XCTAssertTrue(seen.showsTheBench)
        XCTAssertEqual(seen.kind, .feed)
        XCTAssertLessThanOrEqual(seen.longSide, rig.store.all.spotter.maxPictureSide)
        XCTAssertEqual(runner.snapshot?.lastAnswer, "That is part of the desk lamp. A picture came with it.")
        XCTAssertNotNil(runner.snapshot?.timings.answerStartSeconds)

        // 2. Asked to be guided: a fault-finding walkthrough starts, and its first step asks yes or no.
        glasses.say("Okay Spotter guide me through fixing the light", final: true)
        try await rig.reach { $0.turns == 2 && $0.state == .idle }
        var now = try XCTUnwrap(runner.snapshot)
        XCTAssertEqual(now.walk.walk, "lamp-no-light")
        XCTAssertEqual(now.walk.step, 1)
        XCTAssertEqual(now.walk.expect, .yesno)
        XCTAssertTrue(now.lastAnswer?.hasPrefix("Step 1 of 5.") ?? false, "answer: \(now.lastAnswer ?? "none")")

        // 3. "No", with no key word: a reply. The answer picks the next step.
        try await rig.breath()
        glasses.say("no", final: true)
        try await rig.reach { $0.turns == 3 && $0.state == .idle }
        now = try XCTUnwrap(runner.snapshot)
        XCTAssertEqual(brain.asks.last?.kind, .reply)
        XCTAssertEqual(now.walk.step, 2)
        XCTAssertNotNil(brain.asks.last?.image, "a spoken reply takes a fresh picture with it")

        // 4. "Next", with no key word.
        try await rig.breath()
        glasses.say("next", final: true)
        try await rig.reach { $0.turns == 4 && $0.state == .idle }
        now = try XCTUnwrap(runner.snapshot)
        XCTAssertEqual(brain.asks.last?.command, .next)
        XCTAssertEqual(now.walk.step, 3)
        XCTAssertEqual(now.walk.expect, .reading)

        // 5. A side question in the middle of the walkthrough: answered, and the walkthrough stays put.
        glasses.say("Okay Spotter what is this screw for", final: true)
        try await rig.reach { $0.turns == 5 && $0.state == .idle }
        now = try XCTUnwrap(runner.snapshot)
        XCTAssertEqual(now.walk.walk, "lamp-no-light")
        XCTAssertEqual(now.walk.step, 3, "the side question moved the walkthrough")
        let sideAnswer = try XCTUnwrap(now.lastAnswer)

        // 6. "Say that again": from the phone's memory. Nothing goes to the brain.
        let asksBefore = brain.asks.count
        try await rig.breath()
        glasses.say("say that again", final: true)
        try await rig.reach { $0.turns == 6 && $0.state == .idle }
        XCTAssertEqual(brain.asks.count, asksBefore, "\"say that again\" must not ask the brain")
        let spoken = await rig.speech.spoken
        XCTAssertEqual(spoken.suffix(2).joined(separator: " "), sideAnswer)

        // 7. One tap on the temple pauses; a second one resumes.
        glasses.tapTemple()
        try await rig.reach("A tap should pause the session.") { $0.state == .paused }
        XCTAssertEqual(runner.waiting, [.glassesPaused])
        glasses.tapTemple()
        try await rig.reach("A second tap should resume it.") { $0.state == .idle }
        await glassesListen()

        // 8. A call takes the phone's sound, and gives it back.
        let sound = try XCTUnwrap(rig.sound)
        sound.send(.interrupted)
        try await rig.reach("A call should make the session wait.") { $0.state == .paused }
        XCTAssertEqual(runner.waiting, [.soundTaken])
        sound.send(.resumed(SilentAudio.phoneRoute))
        try await rig.reach { $0.state == .idle }

        // 9. The phone's network goes, and comes back.
        rig.network.send(false)
        try await rig.reach("No network should sound like a lost connection.") { $0.state == .connectionLost }
        XCTAssertEqual(runner.waiting, [.noNetwork])
        rig.network.send(true)
        try await rig.reach { $0.state == .idle }

        // 10. The glasses drop out of reach and come back. The walkthrough is where it was.
        glasses.switchOff()
        try await rig.reach("Glasses out of reach should sound like a lost connection.") { $0.state == .connectionLost }
        XCTAssertEqual(runner.waiting, [.glassesLost])
        glasses.switchOn()
        try await rig.reach(timeout: 10, "The session should come back with the glasses.") { $0.state == .idle }
        await glassesListen()
        await firstFrame()
        try await rig.breath()
        glasses.say("where was I", final: true)
        try await rig.reach { $0.turns == 7 && $0.state == .idle }
        now = try XCTUnwrap(runner.snapshot)
        XCTAssertEqual(now.walk.step, 3, "the walkthrough lost its place")
        XCTAssertEqual(brain.starts, 1, "the brain's conversation must be the same one all along")

        // 11. Folding the glasses ends the session: the brain is told, the glasses and the sound are stopped.
        glasses.fold()
        let over = await waitUntil(seconds: 10) { await runner.phase == .off }
        XCTAssertTrue(over, "the session did not end when the glasses were folded")
        XCTAssertEqual(runner.snapshot?.state, .ended)
        XCTAssertNil(runner.snapshot?.lastAnswer, "nothing of the session is kept")
        XCTAssertNil(runner.snapshot?.lastQuestion)
        XCTAssertEqual(brain.ends, 1)
        await status("the glasses session is off") { $0.session == .off }
        XCTAssertEqual(runner.meter.facts.pieces, 0, "the counts of what was heard are dropped with the session")

        let said = rig.recorder.events
        report("runner walkthrough: \(said.count) things written down; tones \(said.filter { $0.hasPrefix("tone:") })")
        XCTAssertEqual(said.filter { $0 == "audio:start:playback" }.count, 1, "one audio engine for the whole session")
        XCTAssertEqual(said.filter { $0 == "brain:start" }.count, 1)
        XCTAssertEqual(
            said.filter { $0 == "tone:listening" }.count, 5,
            "at the start, and after the pause, the call, the network and the glasses came back")
        XCTAssertEqual(
            said.filter { $0 == "tone:connectionLost" }.count, 4, "for the pause, the call, the network and the glasses")
        XCTAssertEqual(said.filter { $0 == "tone:heard" }.count, 7)
        XCTAssertEqual(said.filter { $0 == "tone:ended" }.count, 1)
        XCTAssertEqual(said.last, "audio:stop")
        XCTAssertTrue(try XCTUnwrap(said.firstIndex(of: "brain:end")) < XCTUnwrap(said.firstIndex(of: "audio:stop")))
    }

    // MARK: - Starting and stopping

    func testStopEndsEverythingAndASecondSessionIsANewOne() async throws {
        rig = try RunnerRig(link: link)
        let runner = rig.runner!
        await runner.start()
        try await rig.reach { $0.state == .idle }
        let first = try XCTUnwrap(runner.snapshot?.sessionID)

        // A typed question goes the same way as a spoken one.
        await firstFrame()
        await runner.say("what is this part", withKeyWord: true)
        try await rig.reach { $0.turns == 1 && $0.state == .idle }
        XCTAssertEqual(rig.brain.asks.first?.text, "what is this part")

        await runner.stop()
        XCTAssertEqual(runner.phase, .off)
        XCTAssertEqual(runner.snapshot?.state, .ended)
        await status("the glasses session is off") { $0.session == .off }
        XCTAssertEqual(rig.brain.ends, 1)

        await runner.start()
        try await rig.reach { $0.state == .idle }
        XCTAssertNotEqual(runner.snapshot?.sessionID, first, "a new session has its own conversation")
        XCTAssertEqual(rig.brain.starts, 2)
        XCTAssertEqual(runner.sessions, 2)
        await runner.stop()
        XCTAssertEqual(rig.recorder.events.filter { $0 == "audio:stop" }.count, 2)
    }

    func testAPhoneThatIsNotPairedSaysSoAndStartsNothing() async throws {
        rig = try RunnerRig(link: link, paired: false)
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .off)
        XCTAssertEqual(runner.problem, .notPaired)
        // The wearer hears it: the error tone, then one sentence.
        XCTAssertEqual(
            rig.recorder.events,
            [
                "glasses-when-sound-started:off", "audio:start:playback", "tone:error", "say:\(SessionProblem.notPaired.say)",
                "audio:stop",
            ])
        XCTAssertEqual(rig.brain.starts, 0)
        let now = await link.status
        XCTAssertEqual(now.session, .off)
    }

    func testAStartWithNoGlassesSaysSoAndEndsWhatTheBrainBegan() async throws {
        rig = try RunnerRig(link: link)
        let runner = rig.runner!
        await glasses.remove()
        await status("the glasses are gone") { $0.glasses == nil }

        await runner.start()
        XCTAssertEqual(runner.phase, .off)
        XCTAssertEqual(runner.problem?.code, "no_glasses")
        let said = rig.recorder.events
        XCTAssertTrue(said.contains("tone:error"), "\(said)")
        XCTAssertTrue(said.contains("say:\(GlassesProblem.noGlasses.say)"), "\(said)")
        XCTAssertEqual(said.last, "audio:stop")
        // The brain was told to get ready while the glasses were looked for. It is told that it is over,
        // after the wearer was told what is wrong.
        XCTAssertEqual(rig.brain.starts, 1)
        let ended = await waitUntil(seconds: 5) { [brain = rig.brain] in brain.ends == 1 }
        XCTAssertTrue(ended, "what the brain began was not ended")
        XCTAssertEqual(runner.trace.last, "failed: no_glasses")
    }

    func testAStartWithNoGlassesSaysSoWithoutWaitingForABrainThatDoesNotAnswer() async throws {
        rig = try RunnerRig(link: link, slowBrain: true)
        let runner = rig.runner!
        await glasses.remove()
        await status("the glasses are gone") { $0.glasses == nil }

        // The Mac is asleep: its `/start` does not answer. The wearer still hears at once what is wrong.
        await runner.start()
        XCTAssertEqual(runner.phase, .off)
        XCTAssertEqual(runner.problem?.code, "no_glasses")
        let said = rig.recorder.events
        XCTAssertTrue(said.contains("brain:start-asked"), "\(said)")
        XCTAssertFalse(said.contains("brain:start"), "the brain had not answered when the start gave up: \(said)")
        XCTAssertTrue(said.contains("tone:error"), "\(said)")
        XCTAssertTrue(said.contains("say:\(GlassesProblem.noGlasses.say)"), "\(said)")
        XCTAssertEqual(said.last, "audio:stop")

        // When the brain does answer, what it began is ended.
        rig.slowStart.release()
        let ended = await waitUntil(seconds: 5) { [brain = rig.brain] in brain.starts == 1 && brain.ends == 1 }
        XCTAssertTrue(ended, "what the brain began was not ended")
    }

    func testStopWhileTheBrainHasNotAnsweredItsStartTakesEverythingDown() async throws {
        rig = try RunnerRig(link: link, slowBrain: true)
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .running, runner.problem?.say ?? "")
        try await rig.reach("The loop waits for the brain.") { $0.state == .starting }
        await status("the camera stream runs") { $0.session == .running && $0.stream == .streaming }
        XCTAssertFalse(rig.recorder.events.contains("tone:listening"), "nothing is ready, so nothing says so")

        // Stop. The brain has still not answered: the glasses, the camera and the sound go down all the same.
        let began = ContinuousClock.now
        await runner.stop()
        XCTAssertLessThan(began.duration(to: .now), .seconds(5), "Stop must not wait for the brain")
        XCTAssertEqual(runner.phase, .off)
        XCTAssertEqual(runner.snapshot?.state, .ended)
        let now = await link.status
        XCTAssertEqual(now.session, .off)
        XCTAssertEqual(now.stream, .off)
        XCTAssertEqual(rig.sound?.facts.running, false)
        let said = rig.recorder.events
        XCTAssertTrue(said.contains("tone:ended"), "\(said)")
        XCTAssertEqual(said.last, "audio:stop")
        let stopped = await glassesListen(false, within: 3)
        XCTAssertTrue(stopped, "the glasses' recogniser listens after the session ended")

        // The brain answers at last. Nothing comes back to life.
        rig.slowStart.release()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(rig.recorder.events.contains("tone:listening"))
        XCTAssertFalse(glasses.isListening)
        let after = await link.status
        XCTAssertEqual(after.session, .off)

        // And a new session starts as usual.
        await runner.start()
        XCTAssertEqual(runner.phase, .running, runner.problem?.say ?? "")
        try await rig.reach("The second session should be listening.") { $0.state == .idle }
        let listening = await glassesListen()
        XCTAssertTrue(listening)
        await runner.stop()
    }

    func testStopBeforeTheGlassesAreStartedNeverStartsTheCamera() async throws {
        rig = try RunnerRig(link: link)
        let runner = rig.runner!
        let statuses = Log(await link.statuses())
        // Stop is pressed while the phone's sound is being set up, before the glasses were asked for anything.
        rig.whenSoundStarts.put { await runner.stop() }
        await runner.start()
        XCTAssertEqual(runner.phase, .off)
        XCTAssertNil(runner.problem, "stopping a start is not a problem: \(runner.problem?.say ?? "")")
        let said = rig.recorder.events
        XCTAssertFalse(said.contains("tone:error"), "\(said)")
        XCTAssertEqual(said.last, "audio:stop")
        XCTAssertEqual(rig.brain.starts, 0, "the brain was told to get ready for a session that was stopped")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(statuses.all.allSatisfy { $0.session == .off && $0.stream == .off }, "the glasses were started: \(statuses.all.map(\.session))")
        XCTAssertEqual(link.camera.facts.frames, 0)
        statuses.stop()
    }

    func testAnIPhoneRecogniserThatStopsIsHeardAndShown() async throws {
        rig = try RunnerRig(link: link, fakeHearing: true) { $0.spotter.hearing = .stream }
        let runner = rig.runner!
        await runner.start()
        try await rig.reach { $0.state == .idle }
        _ = rig.recorder.take()

        // What the iPhone's recognisers call when they stop by themselves in the middle of a session.
        await runner.recogniserStopped("made up for the test", in: runner.sessions)
        XCTAssertEqual(runner.hearingProblem?.code, "recogniser_stopped")
        XCTAssertEqual(runner.hearingProblem?.detail, "made up for the test")
        XCTAssertEqual(rig.recorder.take(), ["tone:error"])
        // Again within ten seconds: on the screen, and no second tone.
        await runner.recogniserStopped("again", in: runner.sessions)
        XCTAssertEqual(rig.recorder.take(), [])
        // A report from a session that is over is dropped.
        await runner.recogniserStopped("late", in: runner.sessions - 1)
        XCTAssertEqual(runner.hearingProblem?.detail, "again")
        await runner.stop()
    }

    func testHeyMetaStartStartsASessionFromNothing() async throws {
        rig = try RunnerRig(link: link)
        let runner = rig.runner!
        let voice = VoiceStart(link: link)
        voice.open()
        runner.listenForVoiceStart()
        let listening = await waitUntil(seconds: 5) { [glasses = glasses!] in glasses.hearsVoiceStart }
        XCTAssertTrue(listening, "the app is not listening for a start by voice")

        XCTAssertTrue(glasses.sayHeyMetaStart())
        let started = await waitUntil(seconds: 10) { await runner.phase == .running }
        XCTAssertTrue(started, "\"Hey Meta, start\" did not start a session: \(runner.problem?.say ?? "")")
        try await rig.reach { $0.state == .idle }
        XCTAssertEqual(voice.answered, 1)

        // A second request while the session runs changes nothing.
        XCTAssertTrue(glasses.sayHeyMetaStart())
        let counted = await waitUntil(seconds: 5) { await runner.touches.voiceStarts == 2 }
        XCTAssertTrue(counted)
        XCTAssertEqual(runner.sessions, 1)
        XCTAssertEqual(runner.snapshot?.state, .idle)
        await runner.stop()
        voice.close()
    }

    // MARK: - The other two hearing set-ups, and the other picture way

    func testTheHeadsetSetUpSettlesTheSoundBeforeTheCameraStarts() async throws {
        rig = try RunnerRig(link: link, route: SilentAudio.headsetRoute, fakeHearing: true) {
            $0.spotter.hearing = .headset
            $0.spotter.pictureWay = .still
        }
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .running, runner.problem?.say ?? "")
        try await rig.reach { $0.state == .idle }

        let plan = try XCTUnwrap(runner.plan)
        XCTAssertEqual(plan.audioMode, .headset)
        XCTAssertEqual(plan.steps, [.microphonePermission, .sound, .voiceRoute, .brainWarmUp, .glasses, .loop])
        XCTAssertEqual(runner.trace.map { String($0.split(separator: " ")[0]) }, plan.steps.map(\.rawValue))
        // The sound was set up while the glasses were still off, and the brain was told after that.
        let said = rig.recorder.events
        XCTAssertEqual(Array(said.prefix(3)), ["glasses-when-sound-started:off", "audio:start:headset", "brain:start"])
        XCTAssertEqual(runner.route, SilentAudio.headsetRoute)
        // The "still" picture way does not decode the stream's frames.
        XCTAssertFalse(plan.glasses.decodeFrames)
        XCTAssertFalse(plan.glasses.streamAudio)

        // What the made-up recogniser hears goes the whole way, with a still for a picture.
        await waitUntil(seconds: 5) { [recorder = rig.recorder] in recorder.events.contains("hearing:start") }
        rig.hearing.hear(HeardText("Okay Spotter what is this part", isFinal: true, time: SystemClock().now()))
        try await rig.reach { $0.turns == 1 && $0.state == .idle }
        let picture = try XCTUnwrap(rig.brain.asks.first?.image, "no picture went with the question")
        XCTAssertEqual(PictureCheck(picture)?.kind, .still)

        // The glasses stop being the microphone: the guide must not listen to the phone in the pocket.
        let sound = try XCTUnwrap(rig.sound)
        sound.send(.routeChanged(SilentAudio.phoneRoute))
        try await rig.reach("A lost headset should sound like a lost connection.") { $0.state == .connectionLost }
        XCTAssertEqual(runner.waiting, [.headsetGone])
        sound.send(.routeChanged(SilentAudio.headsetRoute))
        try await rig.reach { $0.state == .idle }

        await runner.stop()
        XCTAssertTrue(rig.recorder.events.contains("hearing:stop"))
    }

    func testTheHeadsetSetUpRefusesWithoutABluetoothMicrophone() async throws {
        rig = try RunnerRig(link: link, route: SilentAudio.phoneRoute, fakeHearing: true) { $0.spotter.hearing = .headset }
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .off)
        XCTAssertEqual(runner.problem, .headsetNotConnected)
        XCTAssertEqual(rig.brain.starts, 0, "nothing is started before the voice route is there")
        let now = await link.status
        XCTAssertEqual(now.session, .off)
        // The sentence is spoken with the sound set up for playing only.
        let said = rig.recorder.events
        XCTAssertEqual(said.filter { $0.hasPrefix("audio:start:") }, ["audio:start:headset", "audio:start:playback"])
        XCTAssertTrue(said.contains("say:\(SessionProblem.headsetNotConnected.say)"))
    }

    func testTheHeadsetSetUpWorksOnThePhonesOwnMicrophoneWhenAllowed() async throws {
        rig = try RunnerRig(link: link, route: SilentAudio.phoneRoute, fakeHearing: true) {
            $0.spotter.hearing = .headset
            $0.voice.headsetNeedsBluetooth = false
        }
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .running, runner.problem?.say ?? "")
        XCTAssertEqual(runner.plan?.steps, [.microphonePermission, .sound, .brainWarmUp, .glasses, .loop])
        await runner.stop()
    }

    func testTheHeadsetSetUpNeedsTheAppOnScreenAndTheMicrophoneAllowed() async throws {
        rig = try RunnerRig(link: link, route: SilentAudio.headsetRoute, fakeHearing: true, onScreen: false) {
            $0.spotter.hearing = .headset
        }
        await rig.runner.start()
        XCTAssertEqual(rig.runner.problem, .needsScreen)
        XCTAssertEqual(rig.runner.phase, .off)
        XCTAssertFalse(rig.recorder.events.contains("audio:start:headset"), "the microphone must not be tried from a locked phone")
        await rig.cleanUp()

        rig = try RunnerRig(link: link, route: SilentAudio.headsetRoute, fakeHearing: true, microphoneAllowed: false) {
            $0.spotter.hearing = .headset
        }
        await rig.runner.start()
        XCTAssertEqual(rig.runner.problem?.code, "phone_microphone_not_allowed")
        XCTAssertEqual(rig.runner.phase, .off)
    }

    func testTheStreamSetUpAsksTheGlassesForSoundAndListensOnThePhone() async throws {
        rig = try RunnerRig(link: link, fakeHearing: true) { $0.spotter.hearing = .stream }
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .running, runner.problem?.say ?? "")
        try await rig.reach { $0.state == .idle }
        let plan = try XCTUnwrap(runner.plan)
        XCTAssertEqual(plan.audioMode, .playback)
        XCTAssertTrue(plan.glasses.streamAudio)
        XCTAssertTrue(plan.glasses.decodeFrames)
        XCTAssertEqual(plan.feed, .stream)
        XCTAssertEqual(plan.steps, [.sound, .brainWarmUp, .glasses, .loop])
        // Simulated glasses cannot send sound, and say so. The session runs all the same.
        let now = await link.status
        XCTAssertEqual(now.problem?.code, "stream_audio_unavailable")
        XCTAssertEqual(now.session, .running)
        let shown = await waitUntil(seconds: 3) { await runner.glassesProblem?.code == "stream_audio_unavailable" }
        XCTAssertTrue(shown, "what the glasses said while they started is on the Session screen")

        // Text and loudness from the recogniser reach the loop: the quiet after the words ends the question.
        await firstFrame()
        await waitUntil(seconds: 5) { [recorder = rig.recorder] in recorder.events.contains("hearing:start") }
        let clock = SystemClock()
        rig.hearing.level(AudioLevel(db: -20, time: clock.now()))
        rig.hearing.hear(HeardText("Okay Spotter what is this part", isFinal: true, time: clock.now()))
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(100))
            rig.hearing.level(AudioLevel(db: -70, time: clock.now()))
        }
        try await rig.reach { $0.turns == 1 && $0.state == .idle }
        XCTAssertEqual(rig.brain.asks.first?.image.flatMap { PictureCheck($0) }?.kind, .feed)
        await runner.stop()
    }

    func testStopWhileTheGlassesAreStillStartingIsNotAFailure() async throws {
        rig = try RunnerRig(link: link)
        let runner = rig.runner!
        let starting = Task { await runner.start() }
        await waitUntil(seconds: 5) { await runner.phase == .starting }
        await runner.stop()
        await starting.value
        let off = await waitUntil(seconds: 10) { await runner.phase == .off }
        XCTAssertTrue(off)
        XCTAssertNil(runner.problem, "stopping a start is not a problem: \(runner.problem?.say ?? "")")
        XCTAssertFalse(rig.recorder.events.contains("tone:error"), "\(rig.recorder.events)")
        await status("the glasses session is off") { $0.session == .off }
        let ended = await waitUntil(seconds: 5) { [brain = rig.brain] in brain.starts == brain.ends }
        XCTAssertTrue(ended, "what the brain began was ended: \(rig.brain.starts) starts, \(rig.brain.ends) ends")
    }

    // MARK: - A problem of the glasses in the middle of a session, as the Session screen shows it

    func testTheLineAboutARecogniserThatCouldNotStartGoesWhenItListensAgain() async throws {
        // The glasses' recogniser is tried again after one second here, not after ten.
        rig = try RunnerRig(link: link) { $0.glasses.speechRetrySeconds = 1 }
        let runner = rig.runner!
        await runner.start()
        XCTAssertEqual(runner.phase, .running, "the session did not start: \(runner.problem?.say ?? "no problem given")")
        try await rig.reach("The session should be listening.") { $0.state == .idle }
        let listening = await glassesListen()
        XCTAssertTrue(listening, "the glasses' recogniser is not listening")
        XCTAssertNil(runner.glassesProblem)

        // The glasses drop out of reach. While they are away, the microphone stops being allowed.
        glasses.switchOff()
        try await rig.reach("Glasses out of reach should sound like a lost connection.") { $0.state == .connectionLost }
        SimulatedGlasses.allow(.microphone, false)
        glasses.switchOn()
        try await rig.reach(timeout: 10, "The session should come back with the glasses.") { $0.state == .idle }

        // The new session cannot listen: the error tone, and a red line on the Session screen.
        let shown = await waitUntil(seconds: 5) { await runner.glassesProblem == .microphoneNotAllowed }
        XCTAssertTrue(shown, "a recogniser that could not start again is not on the screen: \(String(describing: runner.glassesProblem))")
        XCTAssertFalse(glasses.isListening)
        let toned = await waitUntil(seconds: 3) { [recorder = rig.recorder] in recorder.events.contains("tone:error") }
        XCTAssertTrue(toned, "\(rig.recorder.events.suffix(6))")

        // Allowed again. The recogniser is tried again and listens, and the line goes: the problem is over.
        SimulatedGlasses.allow(.microphone, true)
        let again = await glassesListen(true, within: 5)
        XCTAssertTrue(again, "the recogniser was not tried again")
        let gone = await waitUntil(seconds: 3) { await runner.glassesProblem == nil }
        XCTAssertTrue(gone, "the line stayed although the recogniser listens again: \(String(describing: runner.glassesProblem))")
        let now = await link.status
        XCTAssertNil(now.problem, "the status still names a problem that is over")
        // The same session all along, and it hears the wearer.
        XCTAssertEqual(runner.sessions, 1)
        XCTAssertEqual(runner.phase, .running)
        let link = self.link!
        await waitUntil(seconds: 5) { (try? link.camera.frameJPEG(maxSide: 64)) != nil }
        glasses.say("Okay Spotter what is this part", final: true)
        try await rig.reach("A question should be answered after the recogniser came back.") { $0.turns == 1 && $0.state == .idle }
        XCTAssertNil(runner.glassesProblem)
        await runner.stop()
    }
}
