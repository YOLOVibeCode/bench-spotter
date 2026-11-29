import Foundation
import SpotterCoreTesting
import Testing
@testable import SpotterCore

/// A loop on fakes with the walkthrough brain: the desk lamp.
private func lampRig(settings: SpotterSettings = SpotterSettings(), speech: FakeSpeech.Mode = .instant) -> (LoopRig, WalkBrain) {
    let recorder = EventRecorder()
    let brain = WalkBrain(recorder: recorder)
    return (LoopRig(settings: settings, brain: brain, recorder: recorder, speech: speech), brain)
}

/// A loop on fakes with a brain that says what the test tells it to.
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
    fileprivate var tones: [String] { filter { $0.hasPrefix("tone:") }.map { String($0.dropFirst(5)) } }
}

@Suite("Whole sessions: questions")
struct QuestionSessions {
    @Test("a single question: tone, picture, answer a sentence at a time")
    func singleQuestion() async {
        let (rig, _) = scriptedRig(.answer("That is the charging ", "connector. It has ", "four pins."))
        await rig.loop.start()
        #expect(rig.recorder.take() == ["brain:start", "tone:listening"])
        #expect(await rig.loop.snapshot.state == .idle)

        await rig.say("Okay Spotter, what is this connector for?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:what is this connector for?|picture=yes|detail=short",
            "say:That is the charging connector.", "say:It has four pins.",
        ])
        let now = await rig.loop.snapshot
        #expect(now.state == .idle)
        #expect(now.lastQuestion == "what is this connector for?")
        #expect(now.lastAnswer == "That is the charging connector. It has four pins.")
        #expect(now.picture == .attached(bytes: FakePictures.tinyJPEG.count))
        #expect(now.turns == 1)
        #expect(now.brain == BrainStart(brain: "fake", model: "fake"))
        #expect(now.lastError == nil)
        // R10 is measured from the last words to the first sentence: here, the 1.6 s of waiting for quiet.
        #expect(abs((now.timings.answerStartSeconds ?? 0) - 1.6) < 0.01)
    }

    @Test("the picture is taken when the question ends, not when the key word is heard")
    func pictureAtTheEnd() async {
        let (rig, _) = scriptedRig()
        await rig.loop.start()
        await rig.hear("Okay Spotter, what is", final: false)
        #expect(await rig.loop.snapshot.state == .hearing)
        #expect(!rig.recorder.events.contains("picture"))
        await rig.hear("Okay Spotter, what is this connector for?")
        #expect(!rig.recorder.events.contains("picture"))
        await rig.pass(1.6)
        await rig.loop.settle()
        #expect(rig.recorder.events.contains("picture"))
    }

    @Test("a follow-up with no key word, inside 12 seconds and after them")
    func followUp() async {
        let (rig, brain) = scriptedRig(.answer("That is the charging connector."), .answer("That one is the data connector."))
        await rig.loop.start()
        await rig.say("Okay Spotter, what is this connector for?")
        _ = rig.recorder.take()

        await rig.say("And the one next to it?", after: 5)
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:And the one next to it?|picture=yes|detail=short",
            "say:That one is the data connector.",
        ])
        #expect(brain.asks.last?.kind == .question)

        // 13 seconds after that answer: no longer taken.
        await rig.say("And the one under it?", after: 13)
        #expect(rig.recorder.take() == [])
        // With the key word it always is.
        await rig.say("Okay Spotter, and the one under it?")
        #expect(rig.recorder.take().asks == ["ask:question:and the one under it?|picture=yes|detail=short"])
    }

    @Test("say that again: from the phone's memory, nothing is sent")
    func sayThatAgain() async {
        let (rig, brain) = scriptedRig(.answer("That is the charging connector. ", "It has four pins."))
        await rig.loop.start()
        await rig.say("Okay Spotter, what is this connector for?")
        _ = rig.recorder.take()

        await rig.say("Say that again.", after: 4)
        #expect(rig.recorder.take() == ["tone:heard", "say:That is the charging connector.", "say:It has four pins."])
        #expect(brain.asks.count == 1)
        #expect(await rig.loop.snapshot.picture == .notWanted)

        // And once more, with the key word, long after.
        await rig.say("Okay Spotter, say that again.", after: 300)
        #expect(rig.recorder.take().said == ["That is the charging connector.", "It has four pins."])
        #expect(brain.asks.count == 1)
    }

    @Test("say that again with nothing to repeat: the error tone")
    func nothingToRepeat() async {
        let (rig, brain) = scriptedRig()
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.say("Okay Spotter, say that again.")
        #expect(rig.recorder.take() == ["tone:error"])
        #expect(brain.asks.isEmpty)
        #expect(await rig.loop.snapshot.state == .idle)
    }

    @Test("tell me more: the long answer, no picture")
    func tellMeMore() async {
        let (rig, brain) = scriptedRig(.answer("That is the charging connector."), .answer("The long answer."))
        await rig.loop.start()
        await rig.say("Okay Spotter, what is this connector for?")
        _ = rig.recorder.take()
        await rig.say("Tell me more.", after: 4)
        #expect(rig.recorder.take() == ["tone:heard", "ask:command:more:tell me more|picture=no|detail=long", "say:The long answer."])
        #expect(brain.asks.last?.detail == .long)
        #expect(brain.asks.last?.command == .more)
    }

    @Test("the key word alone, and then nothing")
    func keyWordAlone() async {
        let (rig, brain) = scriptedRig()
        await rig.loop.start()
        _ = rig.recorder.take()
        await rig.hear("Okay Spotter.")
        #expect(await rig.loop.snapshot.state == .hearing)
        await rig.pass(6.1)
        #expect(await rig.loop.snapshot.state == .idle)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.isEmpty)
    }

    @Test("room chatter does nothing")
    func chatter() async {
        let (rig, brain) = scriptedRig()
        await rig.loop.start()
        _ = rig.recorder.take()
        for text in ["Pass me the small screwdriver.", "Next.", "Yes.", "Look.", "Stop.", "Goodbye."] {
            await rig.say(text)
        }
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.isEmpty)
        #expect(await rig.loop.snapshot.state == .idle)
    }

    @Test("read that: a full-size photo only when the switch is on")
    func readThat() async {
        let (off, _) = scriptedRig()
        await off.loop.start()
        await off.say("Okay Spotter, read that.")
        #expect(off.pictures.requests == [PictureRequest(way: .frame, fullPhoto: false, maxSide: 1280)])

        var settings = SpotterSettings()
        settings.photoOnRequest = true
        settings.pictureWay = .still
        settings.maxPictureSide = 1024
        let (on, _) = scriptedRig(settings: settings)
        await on.loop.start()
        await on.say("Okay Spotter, read that.")
        await on.say("Okay Spotter, what is this?")
        #expect(on.pictures.requests == [
            PictureRequest(way: .still, fullPhoto: true, maxSide: 1024), PictureRequest(way: .still, fullPhoto: false, maxSide: 1024),
        ])
        #expect(on.recorder.events.contains("picture:photo"))
    }
}

@Suite("Whole sessions: the three kinds of walkthrough")
struct WalkthroughSessions {
    @Test("a path, walked with next (README example 1; R11, R12)")
    func pathWalk() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        _ = rig.recorder.take()

        await rig.say("Okay Spotter, I want to see how the power gets to the bulb. Guide me through the path.")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture",
            "ask:question:I want to see how the power gets to the bulb. Guide me through the path.|picture=yes|detail=short",
            "say:Step 1 of 4. The plug.", "say:Power comes in here from the wall.",
        ])
        var now = await rig.loop.snapshot
        #expect(now.walk == WalkState(walk: "lamp-power-path", step: 1, total: 4))
        #expect(now.stepText == "Step 1 of 4. The plug. Power comes in here from the wall.")

        // "Next" with no key word, and a fresh picture with it.
        await rig.say("Next.")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:next:next|picture=yes|detail=short",
            "say:Step 2 of 4. The switch on the cord.", "say:It breaks the live wire.",
        ])
        await rig.say("Done.")
        await rig.say("Okay.")
        now = await rig.loop.snapshot
        #expect(now.walk.step == 4)
        #expect(rig.recorder.take().asks == [
            "ask:command:next:next|picture=yes|detail=short", "ask:command:next:next|picture=yes|detail=short",
        ])

        // After the last step the walkthrough is over, and "next" means nothing again.
        await rig.say("Next.")
        #expect(rig.recorder.take().said == ["That was the last step.", "The walkthrough is finished."])
        #expect(await rig.loop.snapshot.walk == .none)
        await rig.say("Next.", after: 20)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 5)
    }

    @Test("a 34-step procedure walked with next only (R12)")
    func thirtyFourSteps() async {
        let recorder = EventRecorder()
        let steps = (1...34).map { WalkBrain.Step("Do the thing numbered \($0).") }
        let brain = WalkBrain(recorder: recorder, walks: [WalkBrain.Walk(id: "long-check", words: ["check"], steps: steps)])
        let rig = LoopRig(brain: brain, recorder: recorder)
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the check.")
        for step in 2...34 {
            await rig.say("Next.")
            #expect(await rig.loop.snapshot.walk.step == step)
        }
        #expect(recorder.events.said.last == "Step 34 of 34. Do the thing numbered 34.")
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk == .none)
        #expect(brain.asks.count == 35)
        #expect(brain.asks.dropFirst().allSatisfy { $0.kind == .command && $0.command == .next && $0.image != nil })
    }

    @Test("a checklist, with look (README example 2)")
    func checklist() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through making sure it's sturdy.")
        #expect(await rig.loop.snapshot.walk == WalkState(walk: "lamp-sturdy", step: 1, total: 3, look: true))
        _ = rig.recorder.take()

        // "Look" with no key word: a fresh picture, and the guide says what it sees.
        await rig.say("Look.")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:command:look:look|picture=yes|detail=short",
            "say:I see it. That looks right for step 1.",
        ])
        #expect(await rig.loop.snapshot.walk.step == 1)  // looking does not move on
        // The words of the step are still the step's, not the guide's remark about the picture.
        #expect(await rig.loop.snapshot.stepText?.hasPrefix("Step 1 of 3.") == true)

        await rig.say("Next.")
        await rig.say("Look.")
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 3)
        #expect(brain.asks.map(\.command) == [nil, .look, .next, .look, .next])
        #expect(brain.asks.allSatisfy { $0.image != nil })
    }

    @Test("fault-finding: a yes skips a step, a reading picks the branch (README example 3; R13)")
    func faultFinding() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, how do I go about fixing the light? Guide me through it.")
        #expect(await rig.loop.snapshot.walk == WalkState(walk: "lamp-no-light", step: 1, total: 5, expect: .yesno))
        _ = rig.recorder.take()

        // "Yes" with no key word. The answer picks the next step: step 2 is skipped.
        await rig.say("Yes.", after: 20)
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:reply:Yes.|picture=yes|detail=short",
            "say:Good. Step 3 of 5. Measure the voltage at the bulb holder.", "say:What does the meter read?",
        ])
        #expect(await rig.loop.snapshot.walk == WalkState(walk: "lamp-no-light", step: 3, total: 5, expect: .reading))

        // A reading, spoken a minute later.
        await rig.say("Three point three volts.", after: 60)
        #expect(brain.asks.last?.kind == .reply)
        #expect(brain.asks.last?.text == "Three point three volts.")
        #expect(brain.asks.last?.image != nil)
        #expect(await rig.loop.snapshot.walk.step == 4)  // too low: the "no power" branch
        #expect(rig.recorder.take().said.prefix(2) == ["That is too low.", "Step 4 of 5. There is no power at the holder."])
        // The words kept for the step begin at the step, not at the remark before it.
        #expect(await rig.loop.snapshot.stepText?.hasPrefix("Step 4 of 5. There is no power at the holder.") == true)
    }

    @Test("fault-finding: the other branches")
    func otherBranches() async {
        let (rig, _) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through fixing the light.")
        await rig.say("No, it was loose.", after: 10)
        #expect(await rig.loop.snapshot.walk.step == 2)
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 3)
        await rig.say("It says 230.", after: 10)
        #expect(await rig.loop.snapshot.walk == WalkState(walk: "lamp-no-light", step: 5, total: 5, expect: .yesno))
        await rig.say("Yep.", after: 10)
        #expect(await rig.loop.snapshot.walk == .none)
    }

    @Test("next always moves on, also past a question (R12)")
    func nextPastAQuestion() async {
        let (rig, _) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through fixing the light.")
        _ = rig.recorder.take()
        await rig.say("Next.")
        #expect(rig.recorder.take().said == [
            "Taking that as a yes.", "Step 3 of 5. Measure the voltage at the bulb holder.", "What does the meter read?",
        ])
    }

    @Test("the reply window: two minutes, then the key word is needed (R13)")
    func replyWindow() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through fixing the light.")
        #expect(await rig.loop.snapshot.walk.expect == .yesno)
        _ = rig.recorder.take()

        // 125 seconds later a bare "yes" is no longer taken.
        await rig.say("Yes.", after: 125)
        #expect(rig.recorder.take() == [])
        #expect(brain.asks.count == 1)
        #expect(await rig.loop.snapshot.walk.step == 1)

        // "Next" still is: the walkthrough words have no time limit.
        // And with the key word the reply is taken, however late.
        await rig.say("Okay Spotter, yes.")
        #expect(rig.recorder.take().asks == ["ask:reply:yes.|picture=yes|detail=short"])
        #expect(await rig.loop.snapshot.walk.step == 3)

        // The new question opens a new window: 100 seconds is inside it.
        await rig.say("About 230 volts.", after: 100)
        #expect(await rig.loop.snapshot.walk.step == 5)
    }

    @Test("a yes when nothing was asked is not taken, in a walkthrough either")
    func yesWithoutAQuestion() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Yes.", after: 15)
        await rig.say("Three volts.", after: 15)
        #expect(brain.asks.count == 1)
    }

    @Test("go back, where was I, tell me more: no picture; the step holds (R12)")
    func backWhereMore() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 3)
        _ = rig.recorder.take()

        await rig.say("Go back.")
        #expect(rig.recorder.take() == [
            "tone:heard", "ask:command:back:go back|picture=no|detail=short",
            "say:Going back. Step 2 of 4. The switch on the cord.", "say:It breaks the live wire.",
        ])
        await rig.say("Where was I?", after: 40)
        #expect(rig.recorder.take() == [
            "tone:heard", "ask:command:where:where was I|picture=no|detail=short",
            "say:You are on step 2 of 4: The switch on the cord.", "say:It breaks the live wire.", "say:After it comes step 3.",
        ])
        await rig.say("Tell me more.", after: 40)
        #expect(rig.recorder.take().asks == ["ask:command:more:tell me more|picture=no|detail=long"])
        await rig.say("Say that again.", after: 40)
        #expect(rig.recorder.take().asks == [])
        #expect(await rig.loop.snapshot.walk.step == 2)
        #expect(brain.asks.suffix(3).allSatisfy { $0.image == nil })
        // What the loop keeps as the words of the step is still the step itself.
        #expect(await rig.loop.snapshot.stepText == "Going back. Step 2 of 4. The switch on the cord. It breaks the live wire.")
    }

    @Test("a question in the middle of a walkthrough: answered, and the walkthrough stays where it was (R14)")
    func sideQuestion() async {
        let (rig, _) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        _ = rig.recorder.take()

        await rig.say("Okay Spotter, what does that switch do?")
        #expect(rig.recorder.take() == [
            "tone:heard", "picture", "ask:question:what does that switch do?|picture=yes|detail=short",
            "say:That is part of the desk lamp.", "say:A picture came with it.",
        ])
        var now = await rig.loop.snapshot
        #expect(now.walk == WalkState(walk: "lamp-power-path", step: 2, total: 4))
        #expect(now.stepText == "Step 2 of 4. The switch on the cord. It breaks the live wire.")

        await rig.say("Next.")
        now = await rig.loop.snapshot
        #expect(now.walk.step == 3)
    }

    @Test("leave this walk, and come back to it")
    func leaveAndComeBack() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through the power path.")
        await rig.say("Next.")
        await rig.say("Next.")
        _ = rig.recorder.take()

        await rig.say("Leave this walk.")
        #expect(rig.recorder.take() == [
            "tone:heard", "ask:command:leave:leave this walk|picture=no|detail=short", "say:Leaving the walkthrough.",
            "say:I will remember step 3.",
        ])
        #expect(await rig.loop.snapshot.walk == .none)
        #expect(await rig.loop.snapshot.stepText == nil)

        // Outside the walkthrough its words mean nothing.
        await rig.say("Next.", after: 20)
        #expect(rig.recorder.take() == [])

        await rig.say("Okay Spotter, take me back to the walk.")
        #expect(rig.recorder.take().said.first == "Back to it. Step 3 of 4. The terminal block in the base.")
        #expect(await rig.loop.snapshot.walk == WalkState(walk: "lamp-power-path", step: 3, total: 4))
        await rig.say("Next.")
        #expect(await rig.loop.snapshot.walk.step == 4)
        #expect(brain.asks.count == 6)
    }

    @Test("a walkthrough the notes do not have: the guide says so, and the yes is heard (R15)")
    func noProcedure() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through repainting it.")
        let now = await rig.loop.snapshot
        #expect(now.lastAnswer?.hasPrefix("The notes have no procedure for that.") == true)
        #expect(now.walk == WalkState(walk: nil, expect: .yesno))
        // The guide asked a question, so "yes" is taken although no walkthrough is in progress.
        await rig.say("Yes.", after: 5)
        #expect(brain.asks.last?.kind == .reply)
    }
}

@Suite("Whole sessions: the picture rule")
struct PictureRule {
    @Test("which things carry a fresh picture")
    func table() async {
        let (rig, brain) = lampRig()
        await rig.loop.start()
        await rig.say("Okay Spotter, guide me through fixing the light.")  // a key-word question
        await rig.say("Yes.", after: 5)  // a spoken reply
        await rig.say("Look.")
        await rig.say("Go back.")
        await rig.say("Where was I?")
        await rig.say("Tell me more.")
        await rig.say("Say that again.")  // nothing is sent
        await rig.say("Okay Spotter, what is that?")
        await rig.say("And that one?", after: 4)  // a follow-up
        await rig.say("Next.")
        await rig.say("Leave this walk.")
        let pictures = brain.asks.map { "\($0.command?.rawValue ?? $0.kind.rawValue): \($0.image == nil ? "no" : "yes")" }
        #expect(pictures == [
            "question: yes", "reply: yes", "look: yes", "back: no", "where: no", "more: no", "question: yes", "question: yes",
            "next: yes", "leave: no",
        ])
        #expect(brain.asks.allSatisfy { $0.image == nil || $0.image == FakePictures.tinyJPEG })
    }

    @Test("no picture to be had: the question goes without one, and the screen says why")
    func honestFailure() async {
        let (rig, brain) = scriptedRig()
        await rig.loop.start()
        _ = rig.recorder.take()
        rig.pictures.set(.fails(.notReady))
        await rig.say("Okay Spotter, what is this?")
        #expect(rig.recorder.take() == ["tone:heard", "picture:none", "ask:question:what is this?|picture=no|detail=short", "say:Fake answer."])
        #expect(brain.asks.last?.image == nil)
        #expect(await rig.loop.snapshot.picture == .missing("the camera has given no picture yet"))

        rig.pictures.set(.jpeg(Data()))  // an empty picture is no picture
        await rig.say("Okay Spotter, what is this?")
        #expect(brain.asks.last?.image == nil)
        #expect(await rig.loop.snapshot.picture == .missing("the picture was empty"))
    }

    @Test("a camera that hangs does not hold the question back for long")
    func cameraHangs() async throws {
        let (rig, brain) = scriptedRig()
        await rig.loop.start()
        rig.pictures.set(.hangs)
        await rig.hear("Okay Spotter, what is this?")
        await rig.pass(1.6)
        try await rig.wait { _ in rig.clock.sleepers == 1 }  // the loop is waiting for the picture
        #expect(brain.asks.isEmpty)
        await rig.pass(3.1)  // the 3 seconds a picture may take
        await rig.loop.settle()
        #expect(brain.asks.count == 1)
        #expect(brain.asks.last?.image == nil)
        #expect(await rig.loop.snapshot.picture == .missing("the picture took too long"))
    }
}
