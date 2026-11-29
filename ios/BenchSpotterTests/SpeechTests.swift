import SpotterCore
import XCTest

@testable import BenchSpotter

/// The glasses' own speech recognition as a `TranscriptSource`: the "glasses" hearing set-up.
final class SpeechTests: GlassesTestCase {

    /// Starts a session and a source, and waits until the glasses are listening.
    private func listening(restartSeconds: TimeInterval = 50) async throws -> (GlassesSpeechSource, Log<HeardText>) {
        try await link.start()
        let source = GlassesSpeechSource(link: link, restartSeconds: restartSeconds)
        let heard = Log(try await source.start(vocabulary: ["Okay Spotter"]))
        let glasses = self.glasses!
        let listening = await waitUntil(seconds: 5) { glasses.isListening }
        XCTAssertTrue(listening, "the glasses never started listening")
        return (source, heard)
    }

    func testWhatTheWearerSaysArrivesAsText() async throws {
        let (source, heard) = try await listening()
        let before = SystemClock().now()

        glasses.say("okay spotter what is", final: false)
        glasses.say("okay spotter what is this connector for", final: true, confidence: 0.92)
        let arrived = await heard.wait { $0.count == 2 }
        XCTAssertTrue(arrived, "heard: \(heard.all)")

        let texts = heard.all
        XCTAssertEqual(texts[0].text, "okay spotter what is")
        XCTAssertFalse(texts[0].isFinal)
        XCTAssertNil(texts[0].confidence, "-1 from the glasses means no confidence was given")
        XCTAssertEqual(texts[1].text, "okay spotter what is this connector for")
        XCTAssertTrue(texts[1].isFinal)
        XCTAssertEqual(try XCTUnwrap(texts[1].confidence), 0.92, accuracy: 0.001)
        // The times are on the session's clock, the same one the loop uses.
        XCTAssertGreaterThanOrEqual(texts[0].time, before)
        XCTAssertGreaterThanOrEqual(texts[1].time, texts[0].time)
        XCTAssertLessThanOrEqual(texts[1].time, SystemClock().now())

        let facts = await source.facts
        report("speech: \(facts)")
        XCTAssertTrue(facts.listening)
        XCTAssertEqual(facts.texts, 2)
        XCTAssertNil(facts.problem)
        let levels = await source.audioLevels()
        XCTAssertNil(levels, "the glasses send text, not sound")
        heard.stop()
        await source.stop()
    }

    func testTheWatchdogRestartsARecogniserThatWentQuiet() async throws {
        let (source, heard) = try await listening(restartSeconds: 1.0)
        glasses.say("okay spotter one", final: true)
        let first = await heard.wait { $0.count == 1 }
        XCTAssertTrue(first)

        // The recogniser goes quiet and says nothing about it: the app still believes it is listening.
        glasses.recogniserGoesQuiet()
        let quiet = await glassesListen(false, within: 2)
        XCTAssertTrue(quiet)
        let restartsBefore = await source.facts.restarts
        glasses.say("this is lost", final: true)

        // The timer restarts it, with no error to go by.
        let restarted = await waitUntil(seconds: 6) { [glasses = glasses!] in
            await source.facts.restarts > restartsBefore && glasses.isListening
        }
        XCTAssertTrue(restarted, "the recogniser was not restarted")
        glasses.say("okay spotter two", final: true)
        let second = await heard.wait { $0.contains { $0.text == "okay spotter two" } }
        XCTAssertTrue(second, "nothing arrived after the restart: \(heard.all)")
        // The same stream, all the way through.
        XCTAssertEqual(heard.all.map(\.text), ["okay spotter one", "okay spotter two"])
        let restarts = await source.facts.restarts
        report("watchdog: \(restarts) restarts")
        heard.stop()
        await source.stop()
    }

    func testASentenceThatWasOpenAtARestartIsNotLost() async throws {
        let (source, heard) = try await listening(restartSeconds: 1.0)
        // The wearer has said this much and the recogniser has not finished it yet.
        glasses.say("okay spotter where was", final: false)
        let partial = await heard.wait { $0.count == 1 }
        XCTAssertTrue(partial)

        // The restart comes (after the text has stood still for a moment). The words so far go on as finished.
        let passedOn = await heard.wait(6) { $0.contains { $0.isFinal && $0.text == "okay spotter where was" } }
        XCTAssertTrue(passedOn, "the open sentence was dropped: \(heard.all)")
        let restarted = await waitUntil(seconds: 5) { [glasses = glasses!] in
            await source.facts.restarts >= 1 && glasses.isListening
        }
        XCTAssertTrue(restarted)
        XCTAssertEqual(heard.all.filter(\.isFinal).count, 1, "passed on once, not twice: \(heard.all)")
        heard.stop()
        await source.stop()
    }

    func testARestartWaitsWhileTheWearerIsStillTalking() async throws {
        var patient = config
        patient.speechQuietSeconds = 0.8
        patient.speechRestartGraceSeconds = 30
        try await link.start()
        let source = GlassesSpeechSource(link: link, restartSeconds: 0.5, config: patient)
        let heard = Log(try await source.start(vocabulary: []))
        await glassesListen()

        // Text keeps changing for two seconds: no restart in that time, although one is due.
        for words in ["okay", "okay spotter", "okay spotter guide", "okay spotter guide me", "okay spotter guide me through"] {
            glasses.say(words, final: false)
            try await Task.sleep(for: .milliseconds(400))
        }
        let during = await source.facts.restarts
        XCTAssertEqual(during, 0, "the recogniser was restarted in the middle of a sentence")
        glasses.say("okay spotter guide me through the power path", final: true)
        let finished = await heard.wait { $0.last?.isFinal == true }
        XCTAssertTrue(finished)
        // Between sentences the restart comes.
        let after = await waitUntil(seconds: 5) { await source.facts.restarts >= 1 }
        XCTAssertTrue(after)
        XCTAssertEqual(heard.all.filter(\.isFinal).map(\.text), ["okay spotter guide me through the power path"])
        heard.stop()
        await source.stop()
    }

    func testListeningBeginsWhenTheSessionDoes() async throws {
        let source = GlassesSpeechSource(link: link)
        // No session yet: nothing to listen with, and no error.
        let heard = Log(try await source.start(vocabulary: []))
        let early = await source.facts
        XCTAssertFalse(early.listening)

        try await link.start()
        let listening = await glassesListen()
        XCTAssertTrue(listening)
        glasses.say("okay spotter look", final: true)
        let arrived = await heard.wait { $0.count == 1 }
        XCTAssertTrue(arrived)
        heard.stop()
        await source.stop()
    }

    func testTheWearerIsHeardAgainAfterAPauseAndAfterTheGlassesCameBack() async throws {
        let (source, heard) = try await listening()

        glasses.tapTemple()
        let paused = await events.waitFor(.sessionPaused)
        XCTAssertTrue(paused)
        glasses.tapTemple()
        let resumed = await events.waitFor(.sessionResumed)
        XCTAssertTrue(resumed)
        await glassesListen()
        glasses.say("after the pause", final: true)
        let afterPause = await heard.wait { $0.contains { $0.text == "after the pause" } }
        XCTAssertTrue(afterPause, "heard: \(heard.all)")
        let restarts = await source.facts.restarts
        XCTAssertGreaterThanOrEqual(restarts, 1, "the recogniser has to be started again after a pause")

        // Out of reach and back: a new glasses session, the same stream of text.
        glasses.switchOff()
        let lost = await events.waitFor(.connectionLost)
        XCTAssertTrue(lost)
        glasses.switchOn()
        let back = await events.wait(10) { $0.filter { $0 == .sessionStarted }.count == 2 }
        XCTAssertTrue(back, "events: \(events.all)")
        await glassesListen()
        glasses.say("after coming back", final: true)
        let afterBack = await heard.wait { $0.contains { $0.text == "after coming back" } }
        XCTAssertTrue(afterBack, "heard: \(heard.all)")
        heard.stop()
        await source.stop()
    }

    func testWithoutTheMicrophoneTheGlassesCannotListen() async throws {
        SimulatedGlasses.allow(.microphone, false)
        try await link.start()
        let source = GlassesSpeechSource(link: link)
        do {
            _ = try await source.start(vocabulary: [])
            XCTFail("listening started although the microphone is not allowed")
        } catch {
            XCTAssertEqual(error as? GlassesProblem, .microphoneNotAllowed)
        }
        XCTAssertFalse(glasses.isListening)
    }

    func testARecogniserThatCannotStartAgainIsReportedOnceAndTriedUntilItCan() async throws {
        var quick = config
        quick.speechRetrySeconds = 1
        try await link.start()
        let source = GlassesSpeechSource(link: link, config: quick)
        let heard = Log(try await source.start(vocabulary: []))
        let listening = await glassesListen()
        XCTAssertTrue(listening)
        let problems = Log(link.problems())

        // The glasses drop out of reach. While they are away, the microphone stops being allowed.
        glasses.switchOff()
        let lost = await events.waitFor(.connectionLost)
        XCTAssertTrue(lost)
        SimulatedGlasses.allow(.microphone, false)
        glasses.switchOn()
        let back = await events.wait(10) { $0.filter { $0 == .sessionStarted }.count == 2 }
        XCTAssertTrue(back, "events: \(events.all)")

        // The new session cannot listen. The wearer has to get to know: it is reported, once, however often
        // the source tries again.
        let reported = await problems.wait(5) { $0.contains(.microphoneNotAllowed) }
        XCTAssertTrue(reported, "a recogniser that could not start again said nothing: \(problems.all)")
        XCTAssertFalse(glasses.isListening)
        try await Task.sleep(for: .milliseconds(2500))  // two more tries
        XCTAssertEqual(problems.all.filter { $0 == .microphoneNotAllowed }.count, 1, "\(problems.all)")
        let status = await link.status
        XCTAssertEqual(status.problem, .microphoneNotAllowed, "the Session screen shows it")
        let facts = await source.facts
        XCTAssertEqual(facts.problem, .microphoneNotAllowed)

        // Allowed again. The source listens with no pause, no new session and nobody asking it to.
        SimulatedGlasses.allow(.microphone, true)
        let again = await glassesListen(true, within: 5)
        XCTAssertTrue(again, "the recogniser was not tried again")
        glasses.say("after the microphone came back", final: true)
        let arrived = await heard.wait { $0.contains { $0.text == "after the microphone came back" } }
        XCTAssertTrue(arrived, "heard: \(heard.all)")
        let healed = await source.facts
        XCTAssertNil(healed.problem)
        // The problem is over, so it leaves the status too: the Session screen takes its line away.
        await self.status("the status no longer names the problem") { $0.problem == nil }
        XCTAssertEqual(events.all.filter { $0 == .sessionStarted }.count, 2)
        problems.stop()
        heard.stop()
        await source.stop()
    }

    func testAStopWhileTheRecogniserIsStillStartingLeavesNothingListening() async throws {
        /// The glasses' recogniser, with a start that takes a while longer, as a recogniser on real glasses may.
        struct Slow: TranscriptSource {
            let inner: GlassesSpeechSource
            func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
                let stream = try await inner.start(vocabulary: vocabulary)
                await Task.detached { try? await Task.sleep(for: .milliseconds(400)) }.value
                return stream
            }
            func stop() async { await inner.stop() }
        }
        try await link.start()
        let source = GlassesSpeechSource(link: link)
        let first = FirstThatStarts([.init(name: "glasses", source: Slow(inner: source))])
        let starting = Task { try await first.start(vocabulary: []) }
        let listening = await glassesListen()
        XCTAssertTrue(listening, "the glasses' recogniser should be up while the start is still on its way")

        // The session ends now: folded glasses, tap and hold, Stop. The start has not come back yet.
        await first.stop()
        do {
            _ = try await starting.value
            XCTFail("a start that was stopped handed out a stream")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        let chosen = await first.chosen
        XCTAssertNil(chosen)
        let quiet = await glassesListen(false, within: 3)
        XCTAssertTrue(quiet, "the recogniser was left listening after the stop")

        // It is gone from the link too: a later session does not bring it back.
        await link.stop()
        try await link.start()
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertFalse(glasses.isListening, "a recogniser from an earlier session attached itself to this one")
        let facts = await source.facts
        XCTAssertFalse(facts.listening)
    }

    func testStopEndsTheStream() async throws {
        let (source, heard) = try await listening()
        let stream = try await source.start(vocabulary: [])  // a second start replaces the first
        await glassesListen()
        let ended = expectation(description: "the stream ends")
        let reading = Task {
            for await _ in stream {}
            ended.fulfill()
        }
        await source.stop()
        await fulfillment(of: [ended], timeout: 5)
        reading.cancel()
        let quiet = await glassesListen(false, within: 3)
        XCTAssertTrue(quiet, "the glasses still listen after stop")
        heard.stop()
    }
}
