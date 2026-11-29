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

/// The key word, and then a real question, before the first word of a step. The step has arrived in full, so
/// the brain has counted it: dropped here, it would never be heard, and the next "next" would give the step
/// after it.
@Suite("Whole sessions: a new question before a step was spoken")
struct DisplacedSteps {
    private let said2 = "Step 2 of 5. Do the thing numbered 2."

    /// "Guide me", then "next", then the key word before the first word of step 2. Step 2 arrives in full
    /// behind the key word and waits.
    private func step2Waits(_ rig: LoopRig, _ brain: FakeBrain) async throws {
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }  // the brain has moved on; nothing of step 2 was spoken
        await rig.hear("Okay Spotter")
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take().spokenLines == ["Step 1 of 5. Begin."], "step 2 gives way to the key word")
        let now = await rig.loop.snapshot
        #expect(now.state == .hearing)
        #expect(now.walk == step2)
        #expect(now.turns == 1, "an answer that waits to be spoken is not counted yet")
    }

    @Test("the step is spoken first, then the answer to the question; the next next gives the step after")
    func theStepIsSpokenBeforeTheAnswer() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("That is the plug.", walk: step2),
            .answer("Step 3 of 5. Go on.", walk: step3))
        try await step2Waits(rig, brain)

        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(rig.recorder.take() == [
            "tone:heard", "say:\(said2)", "picture", "ask:question:what is this part?|picture=yes|detail=short",
            "say:That is the plug.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.walk == step2)
        #expect(now.stepText == said2)
        #expect(now.lastQuestion == "what is this part?")
        #expect(now.lastAnswer == "That is the plug.")
        #expect(now.turns == 3, "the step counts once it has been spoken, and so does the answer")

        // "Say that again" is about the question: the step was spoken once and is not owed any more.
        await rig.say("Say that again.")
        #expect(rig.recorder.take() == ["tone:heard", "say:That is the plug."])
        #expect(await rig.loop.snapshot.stepText == said2)

        await rig.say("Next.")
        #expect(rig.recorder.take().spokenLines == ["Step 3 of 5. Go on."])
        #expect(await rig.loop.snapshot.walk == step3)
        #expect(brain.asks.count == 4)
    }

    @Test("an answer that moved nothing is still replaced by the new question")
    func anAnswerThatMovedNothingIsDropped() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1),
            FakeBrain.Reply([.meta(step1), .text("That is the plug.")], holdOpen: true),
            .answer("Pin one is ground.", walk: step1))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        try await rig.wait { $0.timings.firstTextSeconds != nil }  // the side answer is arriving
        await rig.hear("Okay Spotter")
        brain.release()
        await rig.loop.settle()  // it has arrived in full, and nothing of it was spoken
        _ = rig.recorder.take()

        await rig.hear("Okay Spotter, which pin is ground?")
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:which pin is ground?|picture=yes|detail=short", "say:Pin one is ground.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.walk == step1)
        #expect(now.lastAnswer == "Pin one is ground.")
        #expect(now.turns == 2, "the answer that was replaced is never counted")
        #expect(brain.asks.count == 3)
    }

    @Test("a step that had not arrived in full is cancelled, as before: the brain puts it back by itself")
    func aStepStillArrivingIsCancelled() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(),
            // The real brain sends the step it went back to with the next answer.
            .answer("That is the plug.", walk: step1))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }
        _ = rig.recorder.take()

        // The whole question, while step 2 is still on its way.
        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        await rig.loop.settle()
        let events = rig.recorder.take()
        #expect(events.contains("ask:closed"), "the connection was closed: that cancels the step in the brain")
        #expect(events.spokenLines == ["That is the plug."])
        #expect(await rig.loop.snapshot.walk == step1)
        #expect(brain.asks.count == 3)
    }

    @Test("a double tap in place of the question: the step nobody heard, then the one after it")
    func aDoubleTapAfterTheKeyWord() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("Step 3 of 5. Go on.", walk: step3))
        try await step2Waits(rig, brain)

        await rig.loop.glasses(.doubleTap)
        await rig.loop.settle()
        #expect(rig.recorder.take() == [
            "tone:heard", "say:\(said2)", "picture", "ask:command:next:next|picture=yes|detail=short",
            "say:Step 3 of 5. Go on.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.walk == step3)
        #expect(now.stepText == "Step 3 of 5. Go on.")
        #expect(now.turns == 3)
    }

    @Test("say that again in place of the question: the step is said once, and not again before the next answer")
    func sayThatAgainAfterTheKeyWord() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("That is the plug.", walk: step2))
        try await step2Waits(rig, brain)

        await rig.hear("Okay Spotter, say that again.")
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:heard", "say:\(said2)"])
        #expect(await rig.loop.snapshot.turns == 2)

        await rig.say("Okay Spotter, what is this part?")
        #expect(rig.recorder.take().spokenLines == ["That is the plug."])
    }

    /// The same moment with tones that a test can hold back: step 2 waits behind a whole question, the question
    /// has ended, and its "heard" tone is still playing. The step is owed, and nothing of it could be spoken yet.
    private func aQuestionWhoseToneStillPlays(_ replies: FakeBrain.Reply...) async throws -> (
        loop: VoiceLoop, brain: FakeBrain, recorder: EventRecorder, clock: ManualClock, door: Door, asking: Task<Void, Never>
    ) {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [.answer("Step 1 of 5. Begin.", walk: step1), heldStep2()] + replies)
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
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        try await loop.wait { $0.walk.step == 2 }
        await loop.heard(HeardText("Okay Spotter, what is this part?", isFinal: true, time: clock.now()))
        brain.release()
        await loop.settle()
        _ = recorder.take()

        let door = tones.holdNext(.heard)
        clock.advance(by: 1.6)
        let asking = Task { await loop.tick() }
        try await loop.wait { _ in recorder.events.contains("tone:heard") }
        return (loop, brain, recorder, clock, door, asking)
    }

    @Test("a pause before the step could be spoken ahead of the answer: it is spoken after the resume")
    func pausedBeforeTheStepIsSpoken() async throws {
        let (loop, brain, recorder, clock, door, asking) = try await aQuestionWhoseToneStillPlays(
            .answer("Step 3 of 5. Go on.", walk: step3))

        // One tap on the temple.
        await loop.glasses(.sessionPaused)
        door.open()
        await asking.value
        await loop.settle()
        #expect(recorder.take() == ["tone:heard", "tone:connectionLost"])
        #expect(brain.asks.count == 2, "the question was taken before the pause, and nothing went to the brain in it")

        // A second tap: the tone, and the step nobody has heard. The question is said again, as after any pause.
        await loop.glasses(.sessionResumed)
        await loop.settle()
        #expect(recorder.take() == ["tone:listening", "say:\(said2)"])
        var now = await loop.snapshot
        #expect(now.state == .idle)
        #expect(now.turns == 2)

        clock.advance(by: 3)
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        await loop.settle()
        now = await loop.snapshot
        #expect(now.walk == step3)
        #expect(recorder.take().spokenLines == ["Step 3 of 5. Go on."])
    }

    @Test("the key word again before the step could be spoken, and then nothing: the step, then the answer")
    func theKeyWordAgainBeforeTheStepIsSpoken() async throws {
        let (loop, _, recorder, clock, door, asking) = try await aQuestionWhoseToneStillPlays(
            .answer("That is the plug.", walk: step2))

        await loop.heard(HeardText("Okay Spotter", isFinal: true, time: clock.now()))
        #expect(await loop.snapshot.state == .hearing)
        door.open()
        await asking.value
        await loop.settle()
        #expect(
            recorder.take() == ["tone:heard", "picture", "ask:question:what is this part?|picture=yes|detail=short"],
            "the question is asked, and nothing is spoken while the wearer may be about to speak")

        clock.advance(by: 6.1)  // nothing came after the key word
        await loop.tick()
        await loop.settle()
        #expect(recorder.take() == ["say:\(said2)", "say:That is the plug."])
        let now = await loop.snapshot
        #expect(now.state == .idle)
        #expect(now.walk == step2)
        #expect(now.lastAnswer == "That is the plug.")
    }

    @Test("the key word again before the step could be spoken, and then say that again: the step, then the answer")
    func sayThatAgainBeforeTheStepIsSpoken() async throws {
        let (loop, brain, recorder, clock, door, asking) = try await aQuestionWhoseToneStillPlays(
            .answer("That is the plug.", walk: step2), .answer("Step 3 of 5. Go on.", walk: step3))

        await loop.heard(HeardText("Okay Spotter", isFinal: true, time: clock.now()))
        door.open()
        await asking.value
        await loop.settle()  // the answer to the question has arrived too, and waits behind the key word
        _ = recorder.take()

        // The last answer is the one to the question. The step before it has not been heard either.
        await loop.heard(HeardText("Okay Spotter, say that again.", isFinal: true, time: clock.now()))
        await loop.settle()
        #expect(recorder.take() == ["tone:heard", "say:\(said2)", "say:That is the plug."])

        // Nothing is owed any more: the next "next" speaks step 3 only.
        clock.advance(by: 3)
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        await loop.settle()
        #expect(recorder.take().spokenLines == ["Step 3 of 5. Go on."])
        #expect(brain.asks.count == 4)
    }

    @Test("a double tap while the question's tone still plays: the step is still spoken first")
    func aDoubleTapBeforeTheStepIsSpoken() async throws {
        let (loop, brain, recorder, _, door, asking) = try await aQuestionWhoseToneStillPlays(
            .answer("Step 3 of 5. Go on.", walk: step3))

        // "Next" by hand takes the question's place before the question could speak the step.
        await loop.glasses(.doubleTap)
        door.open()
        await asking.value
        await loop.settle()
        #expect(recorder.take() == [
            "tone:heard", "tone:heard", "say:\(said2)", "picture", "ask:command:next:next|picture=yes|detail=short",
            "say:Step 3 of 5. Go on.",
        ])
        #expect(await loop.snapshot.walk == step3)
        #expect(brain.asks.count == 3, "the question that was replaced never went to the brain")
    }

    // An answer the wearer stopped stays unspoken. That holds for a step that is still owed, too.

    @Test("the key word and stop before the step could be spoken: it stays unspoken, also at the next next")
    func stoppedBeforeTheStepIsSpoken() async throws {
        let (loop, brain, recorder, clock, door, asking) = try await aQuestionWhoseToneStillPlays(
            .answer("That is the plug.", walk: step2), .answer("Step 3 of 5. Go on.", walk: step3))

        await loop.heard(HeardText("Okay Spotter, stop.", isFinal: true, time: clock.now()))
        #expect(await loop.snapshot.state == .idle)
        door.open()
        await asking.value
        await loop.settle()
        #expect(recorder.take().spokenLines == [], "nothing is spoken after stop")
        // The answer to the question was still read to its end, silently. It is there for "say that again".
        #expect(await loop.snapshot.lastAnswer == "That is the plug.")

        clock.advance(by: 3)
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        await loop.settle()
        #expect(
            recorder.take() == [
                "tone:heard", "picture", "ask:command:next:next|picture=yes|detail=short", "say:Step 3 of 5. Go on.",
            ], "the step the wearer stopped is not spoken in front of the next one")
        #expect(await loop.snapshot.walk == step3)
        #expect(brain.asks.count == 4)
    }

    @Test("the key word again, then stop: neither the step nor the answer is spoken, also before a later question")
    func theKeyWordAgainAndThenStop() async throws {
        let (loop, _, recorder, clock, door, asking) = try await aQuestionWhoseToneStillPlays(
            .answer("That is the plug.", walk: step2), .answer("Pin one is ground.", walk: step2))

        await loop.heard(HeardText("Okay Spotter", isFinal: true, time: clock.now()))
        door.open()
        await asking.value
        await loop.settle()  // the answer to the question has arrived too, and waits behind the key word
        await loop.heard(HeardText("Stop.", isFinal: true, time: clock.now()))
        await loop.settle()
        #expect(await loop.snapshot.state == .idle)
        #expect(recorder.take().spokenLines == [])

        // A minute later, a new question. Only its own answer is spoken.
        clock.advance(by: 60)
        await loop.heard(HeardText("Okay Spotter, which pin is ground?", isFinal: true, time: clock.now()))
        clock.advance(by: 1.6)
        await loop.tick()
        await loop.settle()
        #expect(recorder.take() == [
            "tone:heard", "picture", "ask:question:which pin is ground?|picture=yes|detail=short", "say:Pin one is ground.",
        ])

        // "Say that again" is about that answer, with nothing in front of it.
        clock.advance(by: 3)
        await loop.heard(HeardText("Say that again.", isFinal: true, time: clock.now()))
        await loop.settle()
        #expect(recorder.take() == ["tone:heard", "say:Pin one is ground."])
    }

    @Test("a double tap while the step is spoken ahead of the answer stops both, and the step is not spoken again")
    func aDoubleTapWhileTheStepIsSpoken() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("That is the plug.", walk: step2),
            .answer("Step 3 of 5. Go on.", walk: step3))
        try await step2Waits(rig, brain)

        await rig.speech.setMode(.manual)  // the voice keeps speaking until it is stopped
        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        try await rig.wait { _ in rig.recorder.events.contains("say:That is the plug.") }
        #expect(await rig.loop.snapshot.state == .speaking)
        await rig.loop.glasses(.doubleTap)
        await rig.loop.settle()
        let events = rig.recorder.take()
        #expect(events.spokenLines == [said2, "That is the plug."])
        #expect(events.last == "speech:stopped")
        #expect(await rig.loop.snapshot.state == .idle)

        await rig.speech.setMode(.instant)
        await rig.say("Next.")
        #expect(rig.recorder.take().spokenLines == ["Step 3 of 5. Go on."])
    }

    @Test("goodbye before the step could be spoken: the session ends and nothing more is said")
    func goodbyeBeforeTheStepIsSpoken() async throws {
        let (loop, brain, recorder, clock, door, asking) = try await aQuestionWhoseToneStillPlays()

        await loop.heard(HeardText("Okay Spotter, goodbye.", isFinal: true, time: clock.now()))
        door.open()
        await asking.value
        await loop.settle()
        let events = recorder.take()
        #expect(events.spokenLines == [])
        #expect(events.contains("tone:ended"))
        #expect(await loop.snapshot.state == .ended)
        #expect(brain.asks.count == 2, "the question was never sent")
    }

    // What follows the step that is spoken first.

    @Test("the brain cannot be reached for the question: the step, then the failure, and no window for a follow-up")
    func theQuestionFailsAfterTheStep() async throws {
        let (rig, brain) = scripted(.answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .unreachable())
        try await step2Waits(rig, brain)

        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(rig.recorder.take() == [
            "tone:heard", "say:\(said2)", "picture", "ask:question:what is this part?|picture=yes|detail=short",
            "tone:connectionLost", "say:I cannot reach the brain.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.walk == step2)
        #expect(now.lastError?.code == "unreachable")
        #expect(now.lastAnswer == said2, "the step is the last answer there is")

        // Speech with no key word, four seconds later, is not a follow-up to a failure.
        await rig.pass(4)
        await rig.hear("And the other one over there?")
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(brain.asks.count == 3)
        #expect(rig.recorder.take() == [])
    }

    @Test("a step with a check, spoken ahead of the answer: a yes after the answer is the reply to that check")
    func aCheckSpokenAheadOfTheAnswer() async throws {
        let check = WalkState(walk: "w", step: 2, total: 5, expect: .yesno)
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1),
            FakeBrain.Reply([.meta(check), .text("Step 2 of 5. Do you hear the tone?")], holdOpen: true),
            .answer("That is the plug.", walk: check), .answer("Step 3 of 5. Go on.", walk: step3))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.walk.step == 2 }
        await rig.hear("Okay Spotter")
        brain.release()
        await rig.loop.settle()
        _ = rig.recorder.take()

        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(rig.recorder.take().spokenLines == ["Step 2 of 5. Do you hear the tone?", "That is the plug."])

        await rig.say("Yes.", after: 4)
        #expect(brain.asks.last?.kind == .reply)
        #expect(brain.asks.count == 4)
        #expect(rig.recorder.take().spokenLines == ["Step 3 of 5. Go on."])
    }

    @Test("a pause after the step was spoken, while the answer still arrives: the answer after the resume, the step not again")
    func pausedAfterTheStepWasSpoken() async throws {
        let (rig, brain) = scripted(
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(),
            FakeBrain.Reply([.meta(step2), .text("That is the plug.")], holdOpen: true))
        try await step2Waits(rig, brain)

        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        try await rig.wait { $0.timings.firstTextSeconds != nil }  // the answer is arriving; the step was spoken
        #expect(rig.recorder.take().spokenLines == [said2])
        await rig.loop.glasses(.sessionPaused)
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:connectionLost"])

        await rig.loop.glasses(.sessionResumed)
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:listening", "say:That is the plug."])
        let now = await rig.loop.snapshot
        #expect(now.turns == 3)
        #expect(now.lastAnswer == "That is the plug.")

        // Nothing is left to say after another pause.
        await rig.loop.glasses(.sessionPaused)
        await rig.loop.glasses(.sessionResumed)
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["tone:connectionLost", "tone:listening"])
    }

    // Which answers are owed.

    @Test("the first step of a walkthrough is owed too: its state names a walkthrough where there was none")
    func theFirstStepIsSpokenBeforeTheAnswer() async throws {
        let (rig, brain) = scripted(
            FakeBrain.Reply([.meta(step1), .text("Step 1 of 5. Begin.")], holdOpen: true),
            .answer("That is the plug.", walk: step1))
        await rig.loop.start()
        await rig.hear("Okay Spotter, guide me through it.")
        await rig.pass(1.6)
        try await rig.wait { $0.walk.step == 1 }
        await rig.hear("Okay Spotter")
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take().spokenLines == [])

        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(rig.recorder.take().spokenLines == ["Step 1 of 5. Begin.", "That is the plug."])
        #expect(await rig.loop.snapshot.stepText == "Step 1 of 5. Begin.")
    }

    @Test("a step the brain cut off is not owed: only the answer to the question is spoken")
    func aStepThatWasCutOffIsNotOwed() async throws {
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

        // The key word, and then the brain ends the step before it is complete.
        await rig.hear("Okay Spotter")
        brain.send(.text("Step 2 of 5. Hold the plug. Then"), .done(BrainDone(interrupted: true)))
        try await rig.wait { $0.lastError?.code == "cut_off" }
        await rig.loop.settle()
        _ = recorder.take()

        await rig.hear("Okay Spotter, what is this part?")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 3 }
        brain.send(.meta(step2), .text("That is the plug. "), .done(BrainDone()))
        await rig.loop.settle()
        #expect(recorder.take().spokenLines == ["That is the plug."])
    }

    @Test("two steps nobody heard, then a question: both steps in order, each once, then the answer")
    func twoStepsNobodyHeard() async throws {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(),
            FakeBrain.Reply([.meta(step3), .text("Step 3 of 5. Go on.")], holdOpen: true),
            .answer("That is the plug.", walk: step3),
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
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        try await loop.wait { $0.walk.step == 2 }
        await loop.heard(HeardText("Okay Spotter", isFinal: true, time: clock.now()))
        brain.release()
        await loop.settle()  // step 2 has arrived in full, and waits
        _ = recorder.take()

        // "Next" by hand, and the key word again while its tone plays: step 3 arrives in full, and waits too.
        let door = tones.holdNext(.heard)
        let tapping = Task { await loop.glasses(.doubleTap) }
        try await loop.wait { _ in recorder.events.contains("tone:heard") }
        await loop.heard(HeardText("Okay Spotter", isFinal: true, time: clock.now()))
        door.open()
        await tapping.value
        try await loop.wait { $0.walk.step == 3 }
        brain.release()
        await loop.settle()
        #expect(recorder.take().spokenLines == [])

        await loop.heard(HeardText("Okay Spotter, what is this part?", isFinal: true, time: clock.now()))
        clock.advance(by: 1.6)
        await loop.tick()
        await loop.settle()
        #expect(recorder.take().spokenLines == [said2, "Step 3 of 5. Go on.", "That is the plug."])
        #expect(await loop.snapshot.walk == step3)
    }

    @Test("a step that waited through a pause, and a double tap while the listening tone plays: the step first")
    func aDoubleTapWhileTheListeningTonePlays() async throws {
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [
            .answer("Step 1 of 5. Begin.", walk: step1), heldStep2(), .answer("Step 3 of 5. Go on.", walk: step3),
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
        await loop.heard(HeardText("Next.", isFinal: true, time: clock.now()))
        try await loop.wait { $0.walk.step == 2 }
        await loop.glasses(.sessionPaused)
        brain.release()
        await loop.settle()  // step 2 arrived in full during the pause
        _ = recorder.take()

        // Resumed. "Next" by hand comes while the tone still plays, before the step could be spoken.
        let door = tones.holdNext(.listening)
        let resuming = Task { await loop.glasses(.sessionResumed) }
        try await loop.wait { _ in recorder.events.contains("tone:listening") }
        await loop.glasses(.doubleTap)
        door.open()
        await resuming.value
        await loop.settle()
        #expect(recorder.take() == [
            "tone:listening", "tone:heard", "say:\(said2)", "picture", "ask:command:next:next|picture=yes|detail=short",
            "say:Step 3 of 5. Go on.",
        ])
        #expect(await loop.snapshot.walk == step3)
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

    @Test("I do, and I don't hear it, as replies to \"Do you hear the tone?\"", arguments: [("I do.", 3), ("I don't hear it.", 2)])
    func repliesSaidWithI(_ reply: String, _ step: Int) async {
        let recorder = EventRecorder()
        let brain = WalkBrain(recorder: recorder, walks: [
            WalkBrain.Walk(id: "tone-check", words: ["tone"], steps: [
                WalkBrain.Step("Press the test button. Do you hear the tone?", expect: .yesno, yes: 3, no: 2),
                WalkBrain.Step("Turn the volume up and press again."),
                WalkBrain.Step("Release the button."),
            ])
        ])
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the tone check.")
        #expect(await rig.loop.snapshot.walk.expect == .yesno)
        _ = recorder.take()

        // Ordinary talk at the bench, while the guide waits for the answer, is not that answer.
        await rig.say("I need the other screwdriver.", after: 20)
        #expect(recorder.take() == [])
        #expect(brain.asks.count == 1)

        await rig.say(reply, after: 4)
        #expect(brain.asks.count == 2)
        #expect(brain.asks.last?.kind == .reply)
        #expect(brain.asks.last?.text == reply)
        #expect(await rig.loop.snapshot.walk.step == step)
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
