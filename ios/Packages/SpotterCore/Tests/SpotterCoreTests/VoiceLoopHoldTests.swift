import Foundation
import SpotterCoreTesting
import Testing
@testable import SpotterCore

private let step1 = WalkState(walk: "w", step: 1, total: 5)
private let step2 = WalkState(walk: "w", step: 2, total: 5)
private let step3 = WalkState(walk: "w", step: 3, total: 5)

/// The answer to "next" that has arrived in the brain's stream and waits there: the state, and a step whose
/// one sentence is complete only when the stream ends.
private func heldStep2() -> FakeBrain.Reply {
    FakeBrain.Reply([.meta(step2), .text("Step 2 of 5. Do the thing numbered 2.")], holdOpen: true)
}

private func scripted(_ replies: FakeBrain.Reply...) -> (LoopRig, FakeBrain) {
    let recorder = EventRecorder()
    let brain = FakeBrain(recorder: recorder, replies: replies)
    return (LoopRig(brain: brain, recorder: recorder), brain)
}

/// A step must never move on without being heard. These are the moments in which an answer arrives and may
/// not be spoken: a pause, a lost connection, the key word with nothing after it.
@Suite("Whole sessions: an answer that arrives while it may not be spoken")
struct UnspokenAnswers {
    @Test("a pause before the answer to next: the step is spoken after the resume, and the next next gives the one after")
    func pausedBeforeTheAnswer() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("Step 3 of 5. Go on.", walk: step3))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }  // the brain has moved on; nothing of step 2 was spoken
        _ = rig.recorder.take()

        // One tap on the temple, before the first word of step 2.
        await rig.loop.glasses(.sessionPaused)
        #expect(rig.recorder.take() == ["tone:connectionLost"])
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take() == [], "nothing is spoken while the session is paused")
        var now = await rig.loop.snapshot
        #expect(now.state == .paused)
        #expect(now.walk == step2)
        #expect(now.turns == 1, "an answer that waits to be spoken is not counted yet")

        // A second tap: the tone, and then the step nobody has heard.
        await rig.loop.glasses(.sessionResumed)
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:listening", "say:Step 2 of 5. Do the thing numbered 2."])
        now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.turns == 2)
        #expect(now.stepText == "Step 2 of 5. Do the thing numbered 2.")

        await rig.say("Next.")
        #expect(rig.recorder.take().spokenLines == ["Step 3 of 5. Go on."])
        #expect(await rig.loop.snapshot.walk == step3)
        #expect(brain.asks.count == 3)
    }

    @Test("the same when the glasses drop out of reach and come back")
    func lostBeforeTheAnswer() async throws {
        let (rig, brain) = scripted(.answer("Step 1 of 5. Begin.", walk: step1), heldStep2())
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }
        await rig.loop.glasses(.connectionLost)
        brain.release()
        await rig.loop.settle()
        _ = rig.recorder.take()
        await rig.loop.glasses(.sessionStarted)
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:listening", "say:Step 2 of 5. Do the thing numbered 2."])
    }

    @Test("a pause and a resume while the answer is still arriving: all of it is spoken, in order")
    func resumedWhileTheAnswerArrives() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder)
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.hear("Okay Spotter, guide me through it.")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 1 }
        brain.send(.meta(step1), .text("Step 1 of 5. Begin. "), .done(BrainDone()))
        try await rig.wait { $0.turns == 1 && $0.state == .idle }
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { _ in brain.asks.count == 2 }
        brain.send(.meta(step2))
        try await rig.wait { $0.walk.step == 2 }
        _ = recorder.take()

        // Paused. The first sentence of the step arrives meanwhile.
        await rig.loop.glasses(.sessionPaused)
        brain.send(.text("Step 2 of 5. Hold the plug. "))
        try await rig.wait { $0.timings.firstTextSeconds != nil }
        #expect(recorder.take() == ["tone:connectionLost"])

        // Resumed: the tone, then what arrived during the pause. The rest follows as it comes.
        await rig.loop.glasses(.sessionResumed)
        #expect(recorder.take() == ["tone:listening", "say:Step 2 of 5. Hold the plug."])
        #expect(await rig.loop.snapshot.state == .speaking)
        brain.send(.text("Then pull it out. "), .done(BrainDone()))
        await rig.loop.settle()
        #expect(recorder.take() == ["say:Then pull it out."])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.turns == 2)
        #expect(now.lastAnswer == "Step 2 of 5. Hold the plug. Then pull it out.")
    }

    @Test("the key word and then nothing while next is being fetched: the step is spoken when the wait is over")
    func keyWordAloneWhileNextIsFetched() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("Step 3 of 5. Go on.", walk: step3))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }
        _ = rig.recorder.take()

        // A slip of the tongue, or the recogniser's own mistake ("okay, spotted it").
        await rig.hear("Okay Spotter")
        #expect(await rig.loop.snapshot.state == .hearing)
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take() == [], "the answer gives way while the wearer may be about to speak")

        await rig.pass(6.1)  // nothing came after the key word
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["say:Step 2 of 5. Do the thing numbered 2."])
        #expect(await rig.loop.snapshot.state == .idle)

        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk == step3)
    }

    @Test("a pause while the heard tone still plays: no picture is taken and nothing is sent")
    func pausedWhileTheHeardTonePlays() async throws {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [
            .answer("Step 1 of 5. Begin.", walk: step1), .answer("Step 2 of 5. Go on.", walk: step2),
        ])
        let tones = SlowTones(recorder: recorder)
        let clock = ManualClock()
        let loop = VoiceLoop(
            brain: brain, speech: FakeSpeech(recorder: recorder), tones: tones, pictures: FakePictures(recorder: recorder),
            clock: clock, sessionID: "test-session", tickSeconds: nil)
        await loop.start()
        await loop.heard(HeardText("Okay Spotter, guide me through it.", isFinal: true, time: clock.now()))
        clock.advance(by: 1.6)
        await loop.tick()
        await loop.settle()
        clock.advance(by: 3)
        _ = recorder.take()

        let door = tones.holdNext(.heard)
        let saying = Task { await loop.heard(HeardText("Next.", isFinal: true, time: clock.now())) }
        try await loop.wait { _ in recorder.events.contains("tone:heard") }
        await loop.glasses(.sessionPaused)
        door.open()
        await saying.value
        await loop.settle()
        #expect(recorder.take() == ["tone:heard", "tone:connectionLost"])
        #expect(brain.asks.count == 1, "the words were taken before the pause, and nothing went to the brain in it")
        var now = await loop.snapshot
        #expect(now.state == .paused)
        #expect(now.walk == step1)

        // Nothing moved, so the wearer says it again after the tone.
        await loop.glasses(.sessionResumed)
        await loop.settle()
        #expect(recorder.take() == ["tone:listening"])
        clock.advance(by: 3)
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        await loop.settle()
        now = await loop.snapshot
        #expect(now.walk == step2)
        #expect(recorder.take().spokenLines == ["Step 2 of 5. Go on."])
    }

    @Test("an answer the wearer stopped stays unspoken, also across a pause")
    func stoppedStaysStopped() async throws {
        let (rig, brain) = scripted(.answer("Step 1 of 5. Begin.", walk: step1), heldStep2())
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }
        await rig.hear("Okay Spotter, stop.")
        #expect(await rig.loop.snapshot.state == .idle)
        await rig.loop.glasses(.sessionPaused)
        brain.release()
        await rig.loop.settle()
        _ = rig.recorder.take()
        await rig.loop.glasses(.sessionResumed)
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:listening"])
        // It is there for "say that again".
        #expect(await rig.loop.snapshot.lastAnswer == "Step 2 of 5. Do the thing numbered 2.")
    }

    @Test("say that again, paused before the first word: it is said after the resume")
    func sayAgainAcrossAPause() async throws {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [.answer("Pin one is ground.")])
        let tones = SlowTones(recorder: recorder)
        let clock = ManualClock()
        let loop = VoiceLoop(
            brain: brain, speech: FakeSpeech(recorder: recorder), tones: tones, pictures: FakePictures(recorder: recorder),
            clock: clock, sessionID: "test-session", tickSeconds: nil)
        await loop.start()
        await loop.heard(HeardText("Okay Spotter, which pin is ground?", isFinal: true, time: clock.now()))
        clock.advance(by: 1.6)
        await loop.tick()
        await loop.settle()
        clock.advance(by: 3)
        _ = recorder.take()

        let door = tones.holdNext(.heard)
        let saying = Task { await loop.heard(HeardText("Say that again.", isFinal: true, time: clock.now())) }
        try await loop.wait { _ in recorder.events.contains("tone:heard") }
        await loop.glasses(.sessionPaused)
        door.open()
        await saying.value
        await loop.settle()
        #expect(recorder.take() == ["tone:heard", "tone:connectionLost"])
        let turns = await loop.snapshot.turns
        await loop.glasses(.sessionResumed)
        await loop.settle()
        #expect(recorder.take() == ["tone:listening", "say:Pin one is ground."])
        #expect(await loop.snapshot.turns == turns + 1)
    }

    @Test("the brain fails during a pause: the wearer is told after the resume, and that is not an answer to follow up on")
    func aProblemToldAfterAPauseOpensNoFollowUp() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder)
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this?")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 1 }
        await rig.loop.glasses(.sessionPaused)
        brain.close(throwing: URLError(.cannotConnectToHost))
        await rig.loop.settle()
        _ = recorder.take()

        await rig.loop.glasses(.sessionResumed)
        await rig.loop.settle()
        #expect(recorder.take() == ["tone:listening", "say:I cannot reach the brain."])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.turns == 1, "counted once, as a failure that is told at once is")
        #expect(now.lastError?.code == "unreachable")

        // Somebody speaks near the wearer, four seconds later, with no key word. After an answer that would be
        // a follow-up, sent with a picture. After a failure it is nothing, as when the failure is told at once.
        await rig.pass(4)
        await rig.hear("And the other one over there?")
        await rig.pass(1.6)
        try await Task.sleep(for: .milliseconds(50))
        #expect(brain.asks.count == 1, "speech with no key word went to the brain after a failure")
        #expect(recorder.take() == [])
        await rig.loop.end()
    }
}

@Suite("Whole sessions: a pause while the brain is still starting")
struct PausedWhileStarting {
    @Test("the listening tone waits for the resume")
    func toneWaitsForTheResume() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder, holdStart: true)
        let rig = LoopRig(brain: brain, recorder: recorder)
        let starting = Task { await rig.loop.start() }
        try await rig.wait { _ in recorder.events.contains("brain:start-begins") }
        #expect(await rig.loop.snapshot.state == .starting)

        await rig.loop.glasses(.sessionPaused)
        brain.startDoor.open()
        await starting.value
        #expect(recorder.take() == ["brain:start-begins", "tone:connectionLost", "brain:start"])
        #expect(await rig.loop.snapshot.state == .paused)

        await rig.loop.glasses(.sessionResumed)
        #expect(recorder.take() == ["tone:listening"])
        #expect(await rig.loop.snapshot.state == .idle)
    }

    @Test("a brain that could not be started is announced at the resume, in place of the listening tone")
    func startProblemIsToldAtTheResume() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder, holdStart: true, startFailure: URLError(.cannotConnectToHost))
        let rig = LoopRig(brain: brain, recorder: recorder)
        let starting = Task { await rig.loop.start() }
        try await rig.wait { _ in recorder.events.contains("brain:start-begins") }
        await rig.loop.glasses(.sessionPaused)
        brain.startDoor.open()
        await starting.value
        #expect(recorder.take() == ["brain:start-begins", "tone:connectionLost", "brain:start-fails"])

        await rig.loop.glasses(.sessionResumed)
        await rig.loop.settle()
        #expect(recorder.take() == ["tone:connectionLost", "say:I cannot reach the brain."])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.lastError?.code == "unreachable")
        #expect(!now.brainReachable)

        // A second pause and resume: the problem was told once, so now it is the listening tone.
        await rig.loop.glasses(.sessionPaused)
        await rig.loop.glasses(.sessionResumed)
        #expect(recorder.take() == ["tone:connectionLost", "tone:listening"])
    }
}

/// People answer in the seconds after the guide has spoken, and with its words.
@Suite("Whole sessions: replies and follow-ups a few seconds after the guide spoke")
struct RepliesSoonAfter {
    @Test("yes, it is, four seconds after the guide's question, moves the walkthrough")
    func yesItIs() async {
        let recorder = EventRecorder()
        let brain = WalkBrain(recorder: recorder)
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through fixing the light.")
        #expect(await rig.loop.snapshot.walk.expect == .yesno)  // "Check the bulb. Is it screwed in firmly?"
        _ = recorder.take()
        await rig.say("Yes, it is.", after: 4)
        #expect(brain.asks.count == 2)
        #expect(brain.asks.last?.kind == .reply)
        #expect(await rig.loop.snapshot.walk.step == 3)
        #expect(recorder.take().first == "tone:heard")
    }

    @Test("the README's follow-up, four seconds after an answer that names the neighbour")
    func andTheOneNextToIt() async {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [
            .answer("That is the charging connector. ", "The one next to it is for data."), .answer("That one is for data."),
        ])
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.say("Okay Spotter, what is this connector for?")
        _ = recorder.take()
        await rig.say("And the one next to it?", after: 4)
        #expect(recorder.take() == [
            "tone:heard", "picture", "ask:question:And the one next to it?|picture=yes|detail=short", "say:That one is for data.",
        ])
        // The guide's own sentence coming back in the same seconds is still not a question.
        await rig.say("That one is for data.", after: 4)
        #expect(recorder.take() == [])
        #expect(brain.asks.count == 2)
    }
}
