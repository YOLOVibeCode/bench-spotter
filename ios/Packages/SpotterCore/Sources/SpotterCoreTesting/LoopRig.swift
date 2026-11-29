import Foundation
import SpotterCore

/// A `VoiceLoop` with a fake behind every interface and a clock that a test moves by hand.
///
///     let rig = LoopRig(brain: WalkBrain(recorder: recorder), recorder: recorder)
///     await rig.loop.start()
///     await rig.say("Okay Spotter, guide me through the power path")
///     await rig.say("next")
///     #expect(rig.recorder.events.contains("say:Step 2 of 4. The switch on the cord."))
public struct LoopRig: Sendable {
    public let clock: ManualClock
    public let recorder: EventRecorder
    public let speech: FakeSpeech
    public let tones: FakeTones
    public let pictures: FakePictures
    public let brain: any BrainClient
    public let settings: SpotterSettings
    public let loop: VoiceLoop

    /// - Parameter recorder: give the same recorder to the brain, so that one list holds the whole session.
    public init(
        settings: SpotterSettings = SpotterSettings(), brain: any BrainClient, recorder: EventRecorder = EventRecorder(),
        speech: FakeSpeech.Mode = .instant, sessionID: String = "test-session"
    ) {
        self.settings = settings
        self.recorder = recorder
        self.clock = ManualClock()
        self.speech = FakeSpeech(recorder: recorder, mode: speech)
        self.tones = FakeTones(recorder: recorder)
        self.pictures = FakePictures(recorder: recorder)
        self.brain = brain
        self.loop = VoiceLoop(
            settings: settings, brain: brain, speech: self.speech, tones: tones, pictures: pictures, clock: clock,
            sessionID: sessionID, tickSeconds: nil)
    }

    /// The wearer says something, and the loop is given the time to act on all of it.
    ///
    /// The clock first moves `after` seconds (3 by default: past the short time in which the loop ignores
    /// everything because it has just spoken). The text arrives finished. Then the clock moves far enough for
    /// the end of a question to be noticed, and the answer is waited for. (With the voice in `manual` mode the
    /// answer does not end by itself: use `hear` and `pass` there.)
    public func say(_ text: String, after seconds: TimeInterval = 3, confidence: Double? = nil) async {
        await pass(seconds)
        await loop.heard(HeardText(text, isFinal: true, confidence: confidence, time: clock.now()))
        await loop.settle()  // a word that is acted on at once has its answer before more time passes
        await pass(max(settings.endSilenceAfterFinal, settings.keyWordHoldSeconds) + 0.1)
        await loop.settle()
    }

    /// The recogniser writes this, and nothing else happens: no time passes.
    public func hear(_ text: String, final: Bool = true) async {
        await loop.heard(HeardText(text, isFinal: final, time: clock.now()))
    }

    /// Time passes, and the loop looks at the clock.
    public func pass(_ seconds: TimeInterval) async {
        clock.advance(by: seconds)
        await loop.tick()
    }

    /// Waits until the loop's snapshot fits, looking again every millisecond. Throws after `timeout` seconds
    /// of real time.
    @discardableResult
    public func wait(timeout: TimeInterval = 5, until fits: @Sendable (LoopSnapshot) -> Bool) async throws -> LoopSnapshot {
        try await loop.wait(timeout: timeout, until: fits)
    }
}

public struct WaitTimedOut: Error, CustomStringConvertible {
    public var last: LoopSnapshot
    public var description: String { "The loop did not get there in time. It was: \(last.state.rawValue)" }
}

extension VoiceLoop {
    /// Waits until the snapshot fits, looking again every millisecond. For tests.
    @discardableResult
    public func wait(timeout: TimeInterval = 5, until fits: @Sendable (LoopSnapshot) -> Bool) async throws -> LoopSnapshot {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            let now = snapshot
            if fits(now) { return now }
            if ContinuousClock.now >= deadline { throw WaitTimedOut(last: now) }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
