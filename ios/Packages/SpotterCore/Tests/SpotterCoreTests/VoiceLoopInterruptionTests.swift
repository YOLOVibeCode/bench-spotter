import Foundation
import SpotterCoreTesting
import Testing
@testable import SpotterCore

private func lampRig(settings: SpotterSettings = SpotterSettings(), speech: FakeSpeech.Mode = .instant) -> (LoopRig, WalkBrain) {
    let recorder = EventRecorder()
    let brain = WalkBrain(recorder: recorder)
    return (LoopRig(settings: settings, brain: brain, recorder: recorder, speech: speech), brain)
}

private func scriptedRig(
    _ replies: FakeBrain.Reply..., settings: SpotterSettings = SpotterSettings(), speech: FakeSpeech.Mode = .instant
) -> (LoopRig, FakeBrain) {
    let recorder = EventRecorder()
    let brain = FakeBrain(recorder: recorder, replies: replies)
    return (LoopRig(settings: settings, brain: brain, recorder: recorder, speech: speech), brain)
}

extension Array where Element == String {
    fileprivate var asks: [String] { filter { $0.hasPrefix("ask:") && $0 != "ask:closed" } }
    fileprivate var said: [String] { filter { $0.hasPrefix("say:") }.map { String($0.dropFirst(4)) } }
}

private let step2 = WalkState(walk: "lamp-power-path", step: 2, total: 4)

@Suite("Whole sessions: stopping, replacing, the guide's own voice")
struct InterruptionSessions {
    @Test("barge-in: only the key word with stop silences the guide")
    func bargeIn() async throws {
        let (rig, brain) = scriptedRig(.answer("That is the charging connector. ", "It has four pins. ", "Pin one is ground."), speech: .manual)
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this connector for?")
        await rig.pass(1.6)
        try await rig.wait { $0.state == .speaking && $0.turns == 0 }
        try await rig.wait { _ in rig.recorder.events.said.count == 3 }
        _ = rig.recorder.take()

        // A bare "stop", a question with the key word, "next": none of them is acted on while it speaks.
        await rig.hear("Stop.")
        await rig.hear("Okay Spotter, what is that other one?")
        await rig.pass(1.6)
        #expect(rig.recorder.take() == [])
        #expect(await rig.loop.snapshot.state == .speaking)

        // The key word and "stop": silence at once, from text that is not even finished.
        await rig.hear("Okay Spotter, stop", final: false)
        #expect(rig.recorder.take() == ["speech:stopped"])
        #expect(await rig.loop.snapshot.state == .idle)
        // The finished version of the same words does nothing more.
        await rig.hear("Okay Spotter, stop.")
        await rig.pass(2)
        #expect(rig.recorder.take() == [])
        #expect(await rig.loop.snapshot.state == .idle)

        // The answer was not thrown away: the brain was not cut off, and "say that again" has all of it.
        await rig.loop.settle()
        #expect(!rig.recorder.events.contains("ask:closed"))
        #expect(await rig.loop.snapshot.lastAnswer == "That is the charging connector. It has four pins. Pin one is ground.")
        #expect(brain.asks.count == 1)
    }

    @Test("stop while the answer is still being fetched: it arrives silently")
    func stopWhileWorking() async throws {
        let (rig, brain) = scriptedRig(FakeBrain.Reply([.meta(.none)], holdOpen: true))
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this?")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 1 }
        #expect(await rig.loop.snapshot.state == .working)
        _ = rig.recorder.take()

        await rig.hear("Okay Spotter, stop.")
        #expect(await rig.loop.snapshot.state == .idle)
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take().said == [])
    }

    @Test("a second question while one is being answered replaces it")
    func replace() async throws {
        let (rig, brain) = scriptedRig(
            FakeBrain.Reply([.meta(.none), .working], holdOpen: true), .answer("Pin one is ground."))
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this connector for?")
        await rig.pass(1.6)
        try await rig.wait { _ in rig.recorder.events.contains("tone:working") }
        #expect(await rig.loop.snapshot.state == .working)
        _ = rig.recorder.take()

        // The wearer starts again. From the key word on, the first answer may no longer speak.
        await rig.hear("Okay Spotter, which pin", final: false)
        #expect(await rig.loop.snapshot.state == .hearing)
        await rig.hear("Okay Spotter, which pin is ground?")
        await rig.pass(1.6)
        await rig.loop.settle()
        let events = rig.recorder.take()
        #expect(events.contains("ask:closed"))  // the first answer's connection was closed: that cancels it
        #expect(events.filter { $0 != "ask:closed" } == [
            "tone:heard", "picture", "ask:question:which pin is ground?|picture=yes|detail=short", "say:Pin one is ground.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.lastQuestion == "which pin is ground?")
        #expect(now.lastAnswer == "Pin one is ground.")
        #expect(now.turns == 1)
        #expect(brain.asks.count == 2)
    }

    @Test("the guide's own voice is not acted on")
    func ownVoice() async throws {
        let said = "Step 3 of 5. Move to the plug. Say next when you are there."
        let (rig, brain) = scriptedRig(
            .answer(said, walk: WalkState(walk: "w", step: 3, total: 5)), speech: .manual)
        await rig.loop.start()
        await rig.hear("Okay Spotter, guide me through it.")
        await rig.pass(1.6)
        try await rig.wait { $0.state == .speaking }
        try await rig.wait { _ in rig.recorder.events.said.count == 2 }
        _ = rig.recorder.take()

        // While it speaks, the microphones hear it.
        await rig.hear("Step 3 of 5. Move to the plug.")
        await rig.hear("Say next when you are there.")
        await rig.hear("Next.")
        #expect(rig.recorder.take() == [])

        // It finishes. The last of its words arrive late, as a recogniser delivers them.
        await rig.speech.finish()
        await rig.loop.settle()
        #expect(await rig.loop.snapshot.state == .idle)
        await rig.pass(0.8)
        await rig.hear("Next.")
        await rig.hear("Say next when you are there.")
        await rig.pass(3)  // past the short time, the whole sentence is still known as its own
        await rig.hear("Say next when you are there.")
        await rig.pass(1.6)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 1)

        // The wearer's own "next" is taken.
        await rig.speech.setMode(.instant)
        brain.enqueue(.answer("Step 4 of 5. Look at the switch.", walk: WalkState(walk: "w", step: 4, total: 5)))
        await rig.hear("Next.")
        await rig.loop.settle()
        #expect(rig.recorder.take().asks == ["ask:command:next:next|picture=yes|detail=short"])
    }

    @Test("the key word while an answer is on its way, and then nothing: the answer is spoken after the wait, and kept for say that again")
    func keyWordThenNothing() async throws {
        let (rig, brain) = scriptedRig(FakeBrain.Reply([.meta(.none), .text("Pin one is ground.")], holdOpen: true))
        await rig.loop.start()
        await rig.hear("Okay Spotter, which pin is ground?")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 1 }
        _ = rig.recorder.take()
        await rig.hear("Okay Spotter")
        brain.release()
        await rig.loop.settle()
        #expect(rig.recorder.take().said == [], "it gives way while the wearer may be about to speak")
        await rig.pass(6.1)
        await rig.loop.settle()
        #expect(await rig.loop.snapshot.state == .idle)
        #expect(rig.recorder.take().said == ["Pin one is ground."])
        await rig.say("Okay Spotter, say that again.")
        #expect(rig.recorder.take().said == ["Pin one is ground."])
    }

    @Test("the key word and stop in two finished pieces of text stop the guide; so do the key word and goodbye")
    func stopInTwoPieces() async throws {
        let (rig, _) = scriptedRig(.answer("That is the charging connector. ", "It has four pins. ", "Pin one is ground."), speech: .manual)
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this connector for?")
        await rig.pass(1.6)
        try await rig.wait { $0.state == .speaking && rig.recorder.events.said.count == 3 }
        _ = rig.recorder.take()

        // The wearer says the key word, breathes, and says "stop". The recogniser writes two pieces.
        await rig.hear("Okay Spotter.")
        await rig.pass(0.6)
        // The guide's own words arrive in between, and are not what stops it.
        await rig.hear("It has four pins.")
        #expect(rig.recorder.take() == [])
        await rig.hear("Stop.")
        #expect(rig.recorder.take() == ["speech:stopped"])
        #expect(await rig.loop.snapshot.state == .idle)
    }
}

@Suite("Whole sessions: taps and buttons")
struct GlassesInputSessions {
    @Test("double tap: stops the answer if one is being spoken")
    func doubleTapStops() async throws {
        let (rig, _) = lampRig(speech: .manual)
        await rig.loop.start()
        await rig.hear("Okay Spotter, guide me through the power path.")
        await rig.pass(1.6)
        try await rig.wait { $0.state == .speaking }
        try await rig.wait { _ in rig.recorder.events.said.count == 2 }
        _ = rig.recorder.take()
        await rig.loop.glasses(.doubleTap)
        #expect(rig.recorder.take() == ["speech:stopped"])
        #expect(await rig.loop.snapshot.state == .idle)
        await rig.loop.settle()
        #expect(await rig.loop.snapshot.walk.step == 1)  // nothing moved
    }

    @Test("double tap: next in a walkthrough, look outside one")
    func doubleTapNextOrLook() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        _ = rig.recorder.take()

        await rig.loop.glasses(.doubleTap)
        await rig.loop.settle()
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:look:look|picture=yes|detail=short", "say:I see a desk lamp.",
        ])

        await rig.say("Okay Spotter, guide me through the power path.")
        _ = rig.recorder.take()
        await rig.loop.glasses(.doubleTap)
        await rig.loop.settle()
        #expect(rig.recorder.take().asks == ["ask:command:next:next|picture=yes|detail=short"])
        #expect(await rig.loop.snapshot.walk.step == 2)
        #expect(brain.asks.count == 3)
    }

    @Test("capture button: a short press is look; other presses are not for the guide")
    func captureButton() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        _ = rig.recorder.take()
        await rig.loop.glasses(.captureButton(.short))
        await rig.loop.settle()
        #expect(rig.recorder.take().asks == ["ask:command:look:look|picture=yes|detail=short"])
        #expect(await rig.loop.snapshot.walk.step == 1)
        await rig.loop.glasses(.captureButton(.hold))
        await rig.loop.glasses(.captureButton(.double))
        await rig.loop.settle()
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 2)
    }

    @Test("a double tap while the answer is being fetched replaces it")
    func doubleTapReplaces() async throws {
        let recorder = EventRecorder()
        let walk = WalkState(walk: "w", step: 1, total: 3)
        let brain = FakeBrain(recorder: recorder, replies: [
            .answer("Step 1 of 3. Begin.", walk: walk), FakeBrain.Reply([.meta(walk)], holdOpen: true),
            .answer("Step 2 of 3. Go on.", walk: WalkState(walk: "w", step: 2, total: 3)),
        ])
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.hear("Okay Spotter, what is this?")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 2 }
        _ = recorder.take()
        await rig.loop.glasses(.doubleTap)
        await rig.loop.settle()
        let events = recorder.take()
        #expect(events.contains("ask:closed"))
        #expect(events.asks == ["ask:command:next:next|picture=yes|detail=short"])
        #expect(await rig.loop.snapshot.walk.step == 2)
    }

    @Test("pause and resume: the walkthrough is kept (R14)")
    func pauseAndResume() async throws {
        let (rig, brain) = lampRig(speech: .manual)
        await rig.loop.start()
        await rig.speech.setMode(.instant)
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.speech.setMode(.manual)
        await rig.pass(3)
        await rig.hear("Next.")
        try await rig.wait { $0.state == .speaking }
        try await rig.wait { _ in rig.recorder.events.said.count == 4 }
        _ = rig.recorder.take()

        // A tap on the temple in the middle of step 2.
        await rig.loop.glasses(.sessionPaused)
        #expect(rig.recorder.take() == ["speech:stopped", "tone:connectionLost"])
        #expect(await rig.loop.snapshot.state == .paused)
        #expect(await rig.loop.snapshot.walk == step2)
        await rig.loop.settle()

        // Nothing is heard while it is paused.
        await rig.hear("Next.")
        await rig.loop.glasses(.doubleTap)
        await rig.pass(5)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 2)

        // A second tap: listening again, on the same step.
        await rig.loop.glasses(.sessionResumed)
        #expect(rig.recorder.take() == ["tone:listening"])
        #expect(await rig.loop.snapshot.state == .idle)
        await rig.speech.setMode(.instant)
        await rig.say("Where was I?")
        #expect(rig.recorder.take().said.first == "You are on step 2 of 4: The switch on the cord.")
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 3)
        #expect(brain.starts == 1)  // one conversation all the way through
        #expect(brain.ends == 0)
    }

    @Test("the glasses drop out of reach and come back: the walkthrough is kept, in the same brain session (R14)")
    func connectionLostAndBack() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        _ = rig.recorder.take()

        await rig.loop.glasses(.connectionLost)
        #expect(rig.recorder.take() == ["tone:connectionLost"])
        #expect(await rig.loop.snapshot.state == .connectionLost)
        await rig.say("Next.")
        #expect(rig.recorder.take() == [])

        await rig.loop.glasses(.sessionStarted)  // the app got a new glasses session
        #expect(rig.recorder.take() == ["tone:listening"])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.walk == step2)
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 3)
        #expect(brain.starts == 1)
        #expect(brain.ends == 0)
        #expect(Set(brain.asks.map(\.session)) == ["test-session"])
    }

    @Test("the session is stopped at the glasses: it ends")
    func stoppedAtTheGlasses() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        _ = rig.recorder.take()
        await rig.loop.glasses(.sessionStopped)
        #expect(rig.recorder.take() == ["tone:ended", "brain:end"])
        #expect(await rig.loop.snapshot.state == .ended)
        #expect(brain.ends == 1)
    }

    @Test("a glasses event can start the session: the session beginning, or a start by voice")
    func startedByTheGlasses() async {
        for event in [GlassesEvent.sessionStarted, .voiceStart] {
            let (rig, _) = scriptedRig()
            #expect(await rig.loop.snapshot.state == .off)
            await rig.loop.glasses(event)
            #expect(rig.recorder.take() == ["brain:start", "tone:listening"])
            // A second one changes nothing.
            await rig.loop.glasses(event)
            #expect(rig.recorder.take() == [])
            #expect(await rig.loop.snapshot.state == .idle)
        }
    }
}

@Suite("Whole sessions: when something goes wrong")
struct FailureSessions {
    @Test("the brain reports an error: the error tone and its sentence")
    func brainError() async {
        let (rig, _) = scriptedRig(.error("not_signed_in", say: "Claude Code on the Mac is not signed in."), .answer("Now it works."))
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.say("Okay Spotter, what is this?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:what is this?|picture=yes|detail=short", "tone:error",
            "say:Claude Code on the Mac is not signed in.",
        ])
        var now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.lastError?.code == "not_signed_in")
        #expect(now.lastError?.tone == .error)
        #expect(now.lastAnswer == nil)  // an error is not an answer: there is nothing to say again
        #expect(now.brainReachable)

        // No follow-up window after an error.
        await rig.say("And this one?", after: 4)
        #expect(rig.recorder.take() == [])
        await rig.say("Okay Spotter, what is this?")
        now = await rig.loop.snapshot
        #expect(now.lastError == nil)
        #expect(now.lastAnswer == "Now it works.")
    }

    @Test("the brain restarted: carry on, without the wearer saying it again")
    func brainRestarted() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        _ = rig.recorder.take()

        brain.interject(.error("brain_restarted", say: "I lost my place and had to start again. Say that once more."))
        await rig.say("Next.")
        // Asked once more by the loop itself. No error tone, nothing said about it; the working tone covers the wait.
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:next:next|picture=yes|detail=short", "tone:working",
            "ask:command:next:next|picture=yes|detail=short", "say:Step 3 of 4. The terminal block in the base.",
            "say:The cord ends here.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.walk.step == 3)
        #expect(now.lastError == nil)
    }

    @Test("the brain restarted after the step had moved: the loop asks where the wearer is, not for next again")
    func brainRestartedAfterTheStepMoved() async {
        let step1 = WalkState(walk: "w", step: 1, total: 3), step2 = WalkState(walk: "w", step: 2, total: 3)
        let (rig, brain) = scriptedRig(
            .answer("Step 1 of 3. Begin.", walk: step1),
            // "Next": the brain says the wearer is on step 2 now, and then loses the answer.
            FakeBrain.Reply([.meta(step2), .error(BrainErrorEvent(code: "brain_restarted", say: "Say that once more."))]),
            .answer("You are on step 2 of 3: carry on. After it comes step 3.", walk: step2))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        _ = rig.recorder.take()
        await rig.say("Next.")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:next:next|picture=yes|detail=short", "tone:working",
            "ask:command:where:where was I|picture=no|detail=short", "say:You are on step 2 of 3: carry on.",
            "say:After it comes step 3.",
        ])
        #expect(brain.asks.last?.resume == WalkPlace(walk: "w", step: 2, total: 3))
        #expect(await rig.loop.snapshot.walk == step2)
    }

    @Test("the brain restarted twice in a row: now the wearer is told")
    func brainRestartedTwice() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        _ = rig.recorder.take()
        let restart = FakeBrain.Reply.error("brain_restarted", say: "I lost my place and had to start again. Say that once more.")
        brain.interject(restart, restart)
        await rig.say("Next.")
        let events = rig.recorder.take()
        #expect(events.asks.count == 2)
        #expect(events.suffix(2) == ["tone:error", "say:I lost my place and had to start again. Say that once more."])
        // The walkthrough is where it was.
        #expect(await rig.loop.snapshot.walk == WalkState(walk: "lamp-power-path", step: 1, total: 4))
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 2)
    }

    @Test("the brain was restarted and has lost everything: the place the loop kept brings the walkthrough back (R14)")
    func brainLostEverything() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        await rig.say("Next.")
        _ = rig.recorder.take()

        brain.loseEverything()
        await rig.say("Where was I?")
        #expect(brain.asks.last?.resume == WalkPlace(walk: "lamp-power-path", step: 3, total: 4))
        let events = rig.recorder.take()
        #expect(events.contains("tone:working"))
        #expect(events.said.first == "You are on step 3 of 4: The terminal block in the base.")
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 4)
        // Outside a walkthrough there is no place to send.
        #expect(brain.asks.first?.resume == nil)
    }

    @Test("the brain cannot be reached: the connection-lost tone, a sentence, and where was I from memory (R14)")
    func brainUnreachable() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        _ = rig.recorder.take()

        brain.interject(.unreachable())
        await rig.say("Next.")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:next:next|picture=yes|detail=short", "tone:connectionLost",
            "say:I cannot reach the brain.",
        ])
        var now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(!now.brainReachable)
        #expect(now.lastError?.code == "unreachable")
        #expect(now.walk == step2)  // the place is kept

        // "Where was I" is answered by the phone: the step from the last state, and the words it was given with.
        brain.interject(.unreachable())
        await rig.say("Where was I?")
        #expect(rig.recorder.take() == [
            "tone:heard", "ask:command:where:where was I|picture=no|detail=short", "tone:connectionLost",
            "say:I cannot reach the brain.", "say:Step 2 of 4. The switch on the cord.", "say:It breaks the live wire.",
        ])
        // And that can be said again.
        await rig.say("Say that again.")
        #expect(rig.recorder.take().said == ["Step 2 of 4. The switch on the cord.", "It breaks the live wire."])

        // The brain is back: the walkthrough goes on from where it was.
        await rig.say("Next.")
        now = await rig.loop.snapshot
        #expect(now.walk.step == 3)
        #expect(now.brainReachable)
        #expect(now.lastError == nil)
    }

    @Test("where was I from memory, when the step was not given with its number")
    func placeFromMemoryWithoutHeading() async {
        let walk = WalkState(walk: "w", step: 7, total: 9)
        let (rig, _) = scriptedRig(.answer("Loosen the two screws on the left.", walk: walk), .unreachable())
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        _ = rig.recorder.take()
        await rig.say("Where was I?")
        #expect(rig.recorder.take().said == [
            "I cannot reach the brain.", "You are on step 7 of 9.", "Loosen the two screws on the left.",
        ])
    }

    @Test("the answer breaks off: what arrived is spoken, then the tone and a sentence")
    func cutOff() async {
        let (rig, _) = scriptedRig(FakeBrain.Reply([.meta(.none), .text("Pin one is ground. Pin two ")], failure: BrainTransportError.endedEarly))
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.say("Okay Spotter, which pin is ground?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:which pin is ground?|picture=yes|detail=short", "say:Pin one is ground.",
            "say:Pin two", "tone:connectionLost", "say:The answer was cut off.",
        ])
        #expect(await rig.loop.snapshot.lastAnswer == "Pin one is ground. Pin two")
    }

    @Test("the brain ends an answer before it is complete: the tone and a sentence, and it does not count as an answer")
    func interruptedByTheBrain() async {
        let step2 = WalkState(walk: "w", step: 2, total: 5), step3 = WalkState(walk: "w", step: 3, total: 5)
        let (rig, brain) = scriptedRig(
            .answer("Step 2 of 5. Hold the plug.", walk: step2),
            // "Next": the brain is stopped on the Mac in the middle of step 3. It says so with `done`.
            FakeBrain.Reply([.meta(step3), .text("Step 3 of 5. Unplug the "), .done(BrainDone(interrupted: true))]))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        _ = rig.recorder.take()
        await rig.say("Next.")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:next:next|picture=yes|detail=short", "say:Step 3 of 5. Unplug the",
            "tone:connectionLost", "say:The answer was cut off.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.lastError?.code == "cut_off")
        // The cut words are not kept as the words of the step.
        #expect(now.stepText == "Step 2 of 5. Hold the plug.")

        // No follow-up window after a cut answer.
        await rig.say("And then what?", after: 4)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 2)
    }

    @Test("an answer with no words in it: the error tone and a sentence, not silence")
    func emptyAnswer() async {
        let (rig, _) = scriptedRig(FakeBrain.Reply([.meta(.none), .done(BrainDone())]))
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.say("Okay Spotter, what is this?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:what is this?|picture=yes|detail=short", "tone:error",
            "say:I have no answer to that. Ask again.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.lastError?.code == "no_answer")
        #expect(now.lastAnswer == nil)
        #expect(now.brainReachable)
    }

    @Test("an answer that ends as interrupted while the wearer is already asking the next question: nothing is said about it")
    func interruptedWhileTheNextQuestionIsAsked() async throws {
        let recorder = EventRecorder()
        let brain = HandBrain(recorder: recorder)
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this connector for?")
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 1 }
        brain.send(.meta(.none), .working)
        try await rig.wait { _ in recorder.events.contains("tone:working") }
        // The wearer asks something else. The first answer's last word is the brain's "interrupted".
        await rig.hear("Okay Spotter, which pin is ground?")
        brain.send(.done(BrainDone(interrupted: true)))
        await rig.pass(1.6)
        try await rig.wait { _ in brain.asks.count == 2 }
        brain.send(.meta(.none), .text("Pin one is ground. "), .done(BrainDone()))
        await rig.loop.settle()
        let events = recorder.events
        #expect(!events.contains("tone:connectionLost"))
        #expect(!events.contains("tone:error"))
        #expect(events.spokenLines == ["Pin one is ground."])
        #expect(await rig.loop.snapshot.lastError == nil)
    }

    @Test("the brain cannot be reached when the session starts, and is there for the first question")
    func startFails() async {
        let (rig, brain) = scriptedRig(.answer("That is the plug."))
        brain.failStart(with: URLError(.cannotConnectToHost))
        await rig.loop.start()
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["brain:start", "tone:connectionLost", "say:I cannot reach the brain."])
        var now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(!now.brainReachable)
        #expect(now.lastAnswer == nil)

        // Still not there: the question says so.
        await rig.say("Okay Spotter, what is this?")
        #expect(rig.recorder.take() == ["tone:heard", "picture", "brain:start", "tone:connectionLost", "say:I cannot reach the brain."])

        // Now it is. The loop starts the brain before it asks.
        brain.failStart(with: nil)
        await rig.say("Okay Spotter, what is this?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "brain:start", "ask:question:what is this?|picture=yes|detail=short", "say:That is the plug.",
        ])
        now = await rig.loop.snapshot
        #expect(now.brainReachable)
        #expect(now.brain == BrainStart(brain: "fake", model: "fake"))
    }

    @Test("a wrong token at the start: the error tone and the brain's sentence")
    func refusedAtStart() async {
        let (rig, brain) = scriptedRig()
        brain.failStart(with: BrainTransportError.http(status: 401, code: "unauthorized", say: "The brain did not accept the token."))
        await rig.loop.start()
        await rig.loop.settle()
        #expect(rig.recorder.take() == ["brain:start", "tone:error", "say:The brain did not accept the token."])
        #expect(await rig.loop.snapshot.lastError?.code == "unauthorized")
    }

    @Test("the working event plays the working tone")
    func workingTone() async {
        let (rig, _) = scriptedRig(FakeBrain.Reply([.meta(.none), .working, .text("Found it."), .done(BrainDone(firstTextMs: 900, totalMs: 1200))]))
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.say("Okay Spotter, where is the switch?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:where is the switch?|picture=yes|detail=short", "tone:working", "say:Found it.",
        ])
        let timings = await rig.loop.snapshot.timings
        #expect(timings.brainFirstTextMs == 900)
        #expect(timings.brainTotalMs == 1200)
    }

    @Test("an answer without the state keeps the state there was")
    func missingMeta() async {
        let walk = WalkState(walk: "w", step: 2, total: 3)
        let (rig, _) = scriptedRig(.answer("Step 2 of 3. Hold it.", walk: walk), FakeBrain.Reply([.text("It is the blue one."), .done(BrainDone())]))
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through it.")
        await rig.say("Okay Spotter, which one?")
        #expect(await rig.loop.snapshot.walk == walk)
    }
}

@Suite("Whole sessions: the start and the end")
struct StartAndEnd {
    @Test("goodbye ends the session, and nothing of it is kept (R9)")
    func goodbye() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        _ = rig.recorder.take()

        await rig.say("Okay Spotter, goodbye.")
        #expect(rig.recorder.take() == ["tone:ended", "brain:end"])
        let now = await rig.loop.snapshot
        #expect(now.state == .ended)
        #expect(now.lastHeard == nil)
        #expect(now.lastQuestion == nil)
        #expect(now.lastAnswer == nil)
        #expect(now.stepText == nil)
        #expect(now.walk == .none)
        #expect(brain.ends == 1)

        // An ended loop does nothing more.
        await rig.say("Okay Spotter, what is this?")
        await rig.loop.glasses(.doubleTap)
        await rig.loop.start()
        await rig.loop.end()
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 1)
    }

    @Test("end session, said while the guide speaks")
    func endWhileSpeaking() async throws {
        let (rig, brain) = scriptedRig(.answer("A long answer that is still being spoken."), speech: .manual)
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is this?")
        await rig.pass(1.6)
        try await rig.wait { $0.state == .speaking }
        _ = rig.recorder.take()
        await rig.hear("Okay Spotter, end session.")
        #expect(rig.recorder.take() == ["speech:stopped", "tone:ended", "brain:end"])
        #expect(await rig.loop.snapshot.state == .ended)
        #expect(brain.ends == 1)
    }

    @Test("the Stop button: end() before anything was said")
    func stopButton() async {
        let (rig, _) = scriptedRig()
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.loop.end()
        #expect(rig.recorder.take() == ["tone:ended", "brain:end"])
    }

    @Test("a loop that was never started ends without a sound")
    func neverStarted() async {
        let (rig, brain) = scriptedRig()
        await rig.loop.end()
        #expect(rig.recorder.take() == [])
        #expect(brain.ends == 0)
        #expect(await rig.loop.snapshot.state == .ended)
    }

    @Test("nothing is heard before the session has started")
    func beforeStart() async {
        let (rig, brain) = scriptedRig()
        await rig.say("Okay Spotter, what is this?")
        await rig.loop.glasses(.doubleTap)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.isEmpty)
    }

    // A pause while the brain is still starting: see `PausedWhileStarting` in VoiceLoopHoldTests.swift.

    @Test("the screen is told of every change, in order")
    func snapshots() async {
        let (rig, _) = scriptedRig(.answer("That is the plug."))
        let stream = await rig.loop.snapshots()
        let watcher = Task {
            var states: [LoopState] = []
            for await snapshot in stream where states.last != snapshot.state { states.append(snapshot.state) }
            return states
        }
        await rig.loop.start()
        await rig.say("Okay Spotter, what is this?")
        await rig.loop.end()
        #expect(await watcher.value == [.off, .starting, .idle, .hearing, .working, .speaking, .idle, .ended])
    }

    @Test("the session id goes with every call, and a new loop makes its own")
    func sessionIDs() async {
        let brain = FakeBrain()
        let made = VoiceLoop(brain: brain, speech: FakeSpeech(), tones: FakeTones(), pictures: FakePictures(), tickSeconds: nil)
        let other = VoiceLoop(brain: brain, speech: FakeSpeech(), tones: FakeTones(), pictures: FakePictures(), tickSeconds: nil)
        #expect(made.sessionID != other.sessionID)
        // The brain takes letters, digits, dot, underscore and hyphen, 64 at most.
        #expect(made.sessionID.count <= 64)
        #expect(made.sessionID.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" })
    }

    @Test("with the real clock the loop notices the end of a question by itself")
    func ticksByItself() async throws {
        var settings = SpotterSettings()
        settings.endSilenceAfterFinal = 0.05
        let recorder = EventRecorder()
        let brain = FakeBrain(recorder: recorder, replies: [.answer("That is the plug.")])
        let clock = SystemClock()
        let loop = VoiceLoop(
            settings: settings, brain: brain, speech: FakeSpeech(recorder: recorder), tones: FakeTones(recorder: recorder),
            pictures: FakePictures(recorder: recorder), clock: clock, tickSeconds: 0.01)
        await loop.start()
        await loop.heard(HeardText("Okay Spotter, what is this?", isFinal: true, time: clock.now()))
        try await loop.wait { $0.turns == 1 }
        #expect(recorder.events.said == ["That is the plug."])
        await loop.end()
    }
}
