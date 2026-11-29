import AVFAudio
import Speech
import SpotterCore
import SpotterCoreTesting
import XCTest

@testable import BenchSpotter

/// The voice layer, piece by piece, with no glasses: the tones, the voice, the audio engine, the sound on
/// its way to a recogniser, the choice between recognisers, and the network watch.
///
/// What a simulator cannot show: any Bluetooth route, the microphone, and Apple's new recognisers, which do
/// not run in it at all. Those parts are checked here only as far as "refuses cleanly".
@MainActor
final class VoiceTests: XCTestCase {

    nonisolated func report(_ line: String) {
        FileHandle.standardError.write(Data("SPOTTER \(line)\n".utf8))
    }

    // MARK: - Tones

    func testTheSixTonesCanBeToldApart() throws {
        var shapes: [String: Tone] = [:]
        for tone in Tone.allCases {
            let notes = ToneShapes.notes(for: tone).filter { $0.hertz > 0 }
            let pitches = notes.map(\.hertz)
            let contour: String
            if pitches.count == 1 {
                contour = notes[0].seconds > 0.2 ? "one long" : "one short"
            } else if Set(pitches).count == 1 {
                contour = "\(pitches.count) the same"
            } else if pitches == pitches.sorted() {
                contour = "\(pitches.count) rising"
            } else if pitches == pitches.sorted(by: >) {
                contour = "\(pitches.count) falling"
            } else {
                contour = "\(pitches.count) mixed"
            }
            XCTAssertNil(shapes[contour], "\(tone.rawValue) has the same shape as \(shapes[contour]?.rawValue ?? ""): \(contour)")
            shapes[contour] = tone
            report("tone \(tone.rawValue): \(contour), \(Int(ToneShapes.seconds(of: tone) * 1000)) ms")

            // Short, and with every pitch and overtone low enough for a narrow Bluetooth voice link.
            XCTAssertLessThanOrEqual(ToneShapes.seconds(of: tone), 0.6)
            for note in notes { XCTAssertLessThanOrEqual(note.hertz * (note.rough ? 5 : 1), 1400) }
        }
        XCTAssertEqual(shapes.count, 6)
    }

    func testAToneIsSoundWithNoClickAtItsEdges() throws {
        for tone in Tone.allCases {
            let samples = ToneFactory.samples(for: tone, sampleRate: 24_000, volume: 0.35)
            XCTAssertEqual(Double(samples.count) / 24_000, ToneShapes.seconds(of: tone), accuracy: 0.002)
            XCTAssertEqual(samples.first ?? 1, 0, accuracy: 0.001, "\(tone.rawValue) starts with a click")
            XCTAssertEqual(samples.last ?? 1, 0, accuracy: 0.001, "\(tone.rawValue) ends with a click")
            let peak = samples.map(abs).max() ?? 0
            XCTAssertGreaterThan(peak, 0.1, "\(tone.rawValue) is silent")
            XCTAssertLessThanOrEqual(peak, 0.35 + 0.001, "\(tone.rawValue) is louder than its volume")
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let buffer = try XCTUnwrap(ToneFactory.buffer(for: .listening, format: format))
        XCTAssertEqual(Double(buffer.frameLength) / 24_000, ToneShapes.seconds(of: .listening), accuracy: 0.002)

        // The sound that keeps the app awake cannot be heard, and is not nothing.
        let quiet = try XCTUnwrap(ToneFactory.quiet(format: format, levelDb: -80))
        let level = StreamAudio.level(of: quiet)
        XCTAssertLessThan(level, -75)
        XCTAssertGreaterThan(level, -110)
    }

    // MARK: - The audio engine

    func testTheAudioEngineStartsPlaysTheTonesAndStops() async throws {
        let audio = AudioIO()
        var options = AudioOptions()
        options.toneVolume = 0  // the simulator plays through the Mac's speakers
        options.silenceKeepsAwake = true
        let events = Log(audio.events())
        let route: AudioRoute
        do {
            route = try await audio.start(.playback, options: options)
        } catch {
            throw XCTSkip("this simulator has no sound to start: \(error.detail ?? error.code)")
        }
        report("audio: \(route.summary), mixable \(route.mixable)")
        XCTAssertNil(route.input, "nothing is recorded in the playback mode")
        XCTAssertNotNil(route.output)
        var facts = audio.facts
        XCTAssertEqual(facts.mode, .playback)
        XCTAssertTrue(facts.running)
        XCTAssertTrue(facts.silencePlaying)

        // The short tones are not waited for. The ones something follows return when they have been heard.
        // What is checked is which of the two happens, not how many milliseconds a busy Mac needs for it:
        // "error" lasts half a second, and a tone that is waited for takes at least its own length.
        let length = ToneShapes.seconds(of: .error)
        var began = ContinuousClock.now
        for _ in 0..<3 { await audio.play(.heard) }
        let unwaited = began.duration(to: .now)
        began = .now
        await audio.play(.error)
        let waited = began.duration(to: .now)
        XCTAssertGreaterThanOrEqual(waited, .milliseconds(Int(length * 1000)), "a tone that is waited for was not")
        XCTAssertLessThan(waited, .seconds(5))
        XCTAssertLessThan(unwaited, .seconds(2), "three blips were waited for: \(unwaited)")
        for tone in Tone.allCases { await audio.play(tone) }
        facts = audio.facts
        XCTAssertEqual(facts.tonesPlayed, 4 + Tone.allCases.count)
        XCTAssertEqual(facts.microphoneBuffers, 0)

        await audio.stop()
        XCTAssertFalse(audio.facts.running)
        // After the stop a tone is not played, and nothing waits for it: shorter than the tone itself.
        began = .now
        await audio.play(.ended)
        XCTAssertLessThan(began.duration(to: .now), .milliseconds(Int(ToneShapes.seconds(of: .ended) * 1000)))
        XCTAssertEqual(audio.facts.tonesPlayed, facts.tonesPlayed)
        events.stop()
    }

    func testTheSoundRouteIsSaidInWords() {
        // The glasses as the phone sees them in the "glasses" and "stream" set-ups: sound out only.
        let playing = AudioRoute(input: nil, output: "BluetoothA2DPOutput", sampleRate: 44100, outputIsBluetooth: true)
        XCTAssertEqual(playing.summary, "to a Bluetooth device, full quality; 44100 Hz")
        // The "headset" set-up.
        XCTAssertEqual(
            SilentAudio.headsetRoute.summary,
            "to a Bluetooth device, call quality; microphone: a Bluetooth device, call quality; 16000 Hz")
        // No glasses connected: the phone by itself.
        XCTAssertEqual(
            SilentAudio.phoneRoute.summary, "to the phone's own speaker; microphone: the phone's own microphone; 48000 Hz")
        XCTAssertEqual(AudioRoute().summary, "to nothing")
        // A kind the list does not know keeps the system's own name.
        XCTAssertEqual(AudioRoute.words("SomethingNew"), "SomethingNew")
        // The stream's size and the recognisers, as a written result names them.
        XCTAssertEqual(GlassesConfig.Resolution.allCases.map(\.pixels), ["360 x 640", "504 x 896", "720 x 1280"])
        XCTAssertEqual(SessionPlan.Recogniser.glasses.words, "the glasses' own")
        XCTAssertEqual(VoiceSettings.Recogniser.automatic.words, "the first that starts")
    }

    // MARK: - The voice

    func testTheVoiceSpeaksASentenceAtATimeAndSaysWhenItIsDone() async throws {
        let speaker = Speaker(volume: 0)
        report("voice: \(speaker.facts.voice ?? "none"); \(Speaker.voices(language: "en-US").count) installed for en-US")
        let idle = await speaker.waitUntilIdle()
        XCTAssertTrue(idle, "with nothing to say it is idle")
        await speaker.speak("One.")
        await speaker.speak("Two.")
        XCTAssertTrue(speaker.isSpeaking)
        let began = ContinuousClock.now
        let finished = await speaker.waitUntilIdle()
        report("voice: two short sentences took \(began.duration(to: .now))")
        XCTAssertTrue(finished, "everything was spoken")
        XCTAssertFalse(speaker.isSpeaking)
        XCTAssertEqual(speaker.facts.sentences, 2)
        XCTAssertEqual(speaker.facts.stalls, 0)
    }

    func testStoppingTheVoiceIsInstantAndItCanSpeakAgain() async throws {
        let speaker = Speaker(volume: 0)
        await speaker.speak("This first sentence is long on purpose, so that it is still being spoken when the stop arrives.")
        await speaker.speak("This one is never spoken.")
        await speaker.speak("Nor is this one.")
        try await Task.sleep(for: .milliseconds(400))
        let waiting = Task { await speaker.waitUntilIdle() }
        try await Task.sleep(for: .milliseconds(50))

        // The three sentences would take more than ten seconds to speak. A stop that waited for any of them
        // would show; how many milliseconds a busy Mac needs for the stop itself is not what is checked.
        let began = ContinuousClock.now
        await speaker.stopSpeaking()
        let completed = await waiting.value
        XCTAssertLessThan(began.duration(to: .now), .seconds(2), "a stop waits for nothing")
        XCTAssertFalse(completed, "a stopped answer was not spoken to the end")
        XCTAssertFalse(speaker.isSpeaking)
        let again = await speaker.waitUntilIdle()
        XCTAssertFalse(again, "it still says: stopped")

        // Right after a stop it speaks again, and what the old sentences still report changes nothing.
        await speaker.speak("Again.")
        let finished = await speaker.waitUntilIdle()
        XCTAssertTrue(finished)
        XCTAssertEqual(speaker.facts.stops, 1)

        // A stop with nothing being spoken does nothing.
        await speaker.stopSpeaking()
        XCTAssertEqual(speaker.facts.stops, 1)
    }

    func testTheBestInstalledVoiceIsChosenAndAVoiceCanBeNamed() throws {
        let voices = Speaker.voices(language: "en-US")
        try XCTSkipIf(voices.isEmpty, "this simulator has no en-US voice")
        // Best first.
        XCTAssertEqual(voices.map(\.quality), voices.map(\.quality).sorted(by: >))
        XCTAssertEqual(Speaker.bestVoice(language: "en-US")?.identifier, voices.first?.id)
        let last = try XCTUnwrap(voices.last)
        XCTAssertEqual(Speaker(voice: last.id).facts.voice, last.id)
        // A voice that is not installed falls back to the best one.
        XCTAssertEqual(Speaker(voice: "no.such.voice").facts.voice, voices.first?.id)
    }

    // MARK: - Sound on its way to a recogniser

    private func sine(_ format: AVAudioFormat, frames: Int, amplitude: Float = 0.5) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            buffer.floatChannelData?[0][frame] = amplitude * sin(2 * .pi * 440 * Float(frame) / Float(format.sampleRate))
        }
        return buffer
    }

    func testSoundIsBroughtToTheFormatARecogniserWants() throws {
        // What Apple's recogniser asks for: 16 kHz, whole numbers, one channel.
        let wanted = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let converter = BufferConverter(target: wanted)

        // From the phone's own microphone: 48 kHz, floating point.
        let phone = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var lengths: [Int] = []
        for _ in 0..<10 { lengths.append(Int(try converter.convert(try sine(phone, frames: 4800)).frameLength)) }
        // The very first piece comes out a little short: the converter holds a few milliseconds back, once.
        XCTAssertEqual(Double(lengths[0]), 1600, accuracy: 400)
        XCTAssertEqual(Double(lengths.dropFirst().reduce(0, +)), 9 * 1600, accuracy: 50, "after that, nine tenths of a second stay that long")
        let piece = try converter.convert(try sine(phone, frames: 4800))
        XCTAssertEqual(piece.format, wanted)
        XCTAssertEqual(StreamAudio.level(of: piece), -9.03, accuracy: 1.0, "the loudness survives")

        // The route changes to a Bluetooth voice link: 8 kHz. The same converter carries on.
        let narrow = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let other = try converter.convert(try sine(narrow, frames: 800))
        XCTAssertEqual(other.format, wanted)
        XCTAssertEqual(Double(other.frameLength), 1600, accuracy: 64)

        // Sound that is in the wanted format already is passed on as it is.
        let same = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: 160))
        same.frameLength = 160
        XCTAssertTrue(try converter.convert(same) === same)
    }

    func testACopyOfSoundBelongsToNobodyElse() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let original = try sine(format, frames: 160)
        let copy = try XCTUnwrap(AudioBuffers.copy(original))
        XCTAssertFalse(copy === original)
        XCTAssertEqual(copy.frameLength, 160)
        original.floatChannelData?[0][10] = 9
        XCTAssertNotEqual(copy.floatChannelData?[0][10], 9)
        XCTAssertEqual(AudioBuffers.describe(format), "16000 Hz, 1 channel, Float32")
    }

    // MARK: - The recognisers

    func testTheIPhonesNewRecognisersRefuseCleanlyInASimulator() async throws {
        let silence = AudioFeed(name: "test", buffers: { AsyncStream { $0.finish() } }, levels: { AsyncStream { $0.finish() } })
        let can = await AnalyzerSpeechSource.availability(locale: Locale(identifier: "en-US"))
        report("recognisers here: speech \(can.speech), dictation \(can.dictation), older one on the phone \(LegacySpeechSource.worksOnDevice(locale: Locale(identifier: "en-US")))")
        #if !targetEnvironment(simulator)
            throw XCTSkip("on a phone the new recognisers start: this test is about a simulator, where they cannot")
        #else
            // Apple's new recogniser does not run in a simulator. It has to say so, and leave nothing running.
            let speech = AnalyzerSpeechSource(feed: silence, engine: .speech)
            do {
                _ = try await speech.start(vocabulary: ["next"])
                XCTFail("the speech recogniser started in a simulator")
            } catch let problem as HearingProblem {
                report("speech recogniser: \(problem)")
            }
            let facts = await speech.facts
            XCTAssertFalse(facts.listening)
            XCTAssertNotNil(facts.problem)
            await speech.stop()

            // The dictation engine is listed here, and may or may not find a model to run with. Whichever
            // it is, nothing is left listening once it was stopped or had refused.
            let dictation = AnalyzerSpeechSource(feed: silence, engine: .dictation)
            do {
                _ = try await dictation.start(vocabulary: [])
                report("dictation recogniser: started")
                await dictation.stop()
            } catch {
                report("dictation recogniser: \(error)")
                let refused = await dictation.facts
                XCTAssertNotNil(refused.problem)
            }
            let after = await dictation.facts
            XCTAssertFalse(after.listening)
        #endif
    }

    func testTheOlderRecogniserRefusesALanguageItDoesNotKnowAndAsksTheOwnerForNothing() async throws {
        let silence = AudioFeed(name: "test", buffers: { AsyncStream { $0.finish() } }, levels: { AsyncStream { $0.finish() } })
        // A language this phone cannot recognise by itself: it refuses, and asks the owner for nothing.
        let unknown = LegacySpeechSource(feed: silence, locale: Locale(identifier: "tlh"))
        do {
            _ = try await unknown.start(vocabulary: [])
            XCTFail("the older recogniser started for a language it does not know")
        } catch let problem as HearingProblem {
            report("older recogniser, unknown language: \(problem)")
            if case .unavailable = problem {} else { XCTFail("\(problem)") }
        }
        XCTAssertFalse(unknown.facts.listening)
        XCTAssertNotNil(unknown.facts.problem)
        await unknown.stop()
    }

    func testTheOlderRecogniserNeverSendsSoundAway() {
        // Every task of the older recogniser is made with this request. It is the one place that decides
        // where the sound may go, and no task is started here: that would ask the simulator for a permission
        // nobody can give.
        let request = LegacySpeechSource.makeRequest(hints: ["Okay Spotter", "next"])
        XCTAssertTrue(request.requiresOnDeviceRecognition, "the older recogniser may send sound to a server")
        XCTAssertTrue(request.shouldReportPartialResults)
        XCTAssertEqual(request.contextualStrings, ["Okay Spotter", "next"])
    }

    func testAStopThatArrivesWhileARecogniserIsStartingIsNotLost() async throws {
        /// A recogniser that takes a while to start and does not look at whether anybody still wants it.
        final class Slow: TranscriptSource {
            let recorder: EventRecorder
            let fails: Bool
            init(recorder: EventRecorder, fails: Bool = false) {
                self.recorder = recorder
                self.fails = fails
            }
            func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> {
                recorder.add("slow:start-begins")
                await Task.detached { try? await Task.sleep(for: .milliseconds(300)) }.value
                if fails { throw HearingProblem.unavailable("not here") }
                recorder.add("slow:started")
                return AsyncStream { _ in }
            }
            func stop() async { recorder.add("slow:stop") }
        }
        let recorder = EventRecorder()
        let never = FakeTranscriptSource(recorder: recorder)
        let first = FirstThatStarts([.init(name: "slow", source: Slow(recorder: recorder)), .init(name: "next", source: never)])
        let starting = Task { try await first.start(vocabulary: []) }
        let begun = await waitUntil(seconds: 3) { recorder.events.contains("slow:start-begins") }
        XCTAssertTrue(begun)
        await first.stop()  // the session ended
        do {
            _ = try await starting.value
            XCTFail("a start that was stopped handed out a stream")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(recorder.events, ["slow:start-begins", "slow:started", "slow:stop"], "it was stopped once it had started")
        let chosen = await first.chosen
        XCTAssertNil(chosen)

        // The same when the one that was starting refuses: the next one is not tried for a session that is over.
        let other = EventRecorder()
        let untouched = FakeTranscriptSource(recorder: other)
        let second = FirstThatStarts([.init(name: "slow", source: Slow(recorder: other, fails: true)), .init(name: "next", source: untouched)])
        let again = Task { try await second.start(vocabulary: []) }
        await waitUntil(seconds: 3) { other.events.contains("slow:start-begins") }
        await second.stop()
        do {
            _ = try await again.value
            XCTFail("a start that was stopped handed out a stream")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(other.events, ["slow:start-begins"], "nothing else was started")
    }

    func testTheFirstRecogniserThatStartsDoesTheListening() async throws {
        struct Refuses: TranscriptSource {
            func start(vocabulary: [String]) async throws -> AsyncStream<HeardText> { throw HearingProblem.unavailable("not here") }
            func stop() async {}
        }
        let recorder = EventRecorder()
        let good = FakeTranscriptSource(recorder: recorder, hasAudio: true)
        let never = FakeTranscriptSource(recorder: EventRecorder())
        let first = FirstThatStarts([
            .init(name: "speech", source: Refuses()), .init(name: "legacy", source: good), .init(name: "last", source: never),
        ])
        XCTAssertEqual(first.names, ["speech", "legacy", "last"])
        let stream = try await first.start(vocabulary: ["next"])
        let chosen = await first.chosen
        XCTAssertEqual(chosen, "legacy")
        let refusals = await first.refusals
        XCTAssertEqual(refusals, ["speech: not here"])
        XCTAssertEqual(good.vocabulary, ["next"])
        XCTAssertTrue(never.vocabulary.isEmpty, "the ones after the first that starts are not touched")
        let levels = await first.audioLevels()
        XCTAssertNotNil(levels, "the loudness comes from the one that listens")

        let texts = Log(stream)
        good.hear(HeardText("next", isFinal: true, time: 1))
        let arrived = await texts.wait { $0.count == 1 }
        XCTAssertTrue(arrived)
        await first.stop()
        XCTAssertEqual(recorder.events, ["hearing:start", "hearing:stop"])

        // When none starts, the reasons are all there.
        let none = FirstThatStarts([.init(name: "a", source: Refuses()), .init(name: "b", source: Refuses())])
        do {
            _ = try await none.start(vocabulary: [])
            XCTFail("it started with nothing to start")
        } catch let problem as HearingProblem {
            XCTAssertEqual(problem, .noneStarted(["a: not here", "b: not here"]))
        }
    }

    func testTheMeterCountsWhatIsHeardAndKeepsNoMoreThanItShows() async throws {
        let inner = FakeTranscriptSource()
        let meter = HearingMeter()
        let metered = MeteredSource(inner: inner, meter: meter)
        let texts = Log(try await metered.start(vocabulary: []))

        inner.hear(HeardText("okay", isFinal: false, time: 10.0))
        inner.hear(HeardText("okay spotter what", isFinal: false, time: 10.4))
        inner.hear(HeardText("Okay Spotter, what is this?", isFinal: true, time: 11.0))
        inner.hear(HeardText("next", isFinal: true, time: 15.0))
        await texts.wait { $0.count == 4 }
        XCTAssertEqual(texts.all.map(\.text), ["okay", "okay spotter what", "Okay Spotter, what is this?", "next"], "everything goes through unchanged")

        let facts = meter.facts
        XCTAssertEqual(facts.pieces, 4)
        XCTAssertEqual(facts.finals, 2)
        XCTAssertEqual(facts.words, 6)
        XCTAssertEqual(facts.lastAt, 15.0)
        XCTAssertEqual(try XCTUnwrap(facts.finalLagLow), 0.6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(facts.finalLagHigh), 0.6, accuracy: 0.001)
        // A changing piece takes the place of its earlier version on the screen.
        XCTAssertEqual(meter.lines.map(\.text), ["Okay Spotter, what is this?", "next"])

        for index in 0..<100 { inner.hear(HeardText("piece \(index)", isFinal: true, time: 20 + Double(index))) }
        await texts.wait { $0.count == 104 }
        XCTAssertEqual(meter.lines.count, HearingMeter.kept)
        meter.clear()
        XCTAssertEqual(meter.facts, HearingMeter.Facts())
        XCTAssertTrue(meter.lines.isEmpty)
        await metered.stop()
        texts.stop()
    }

    // MARK: - The network

    func testANetworkThatGoesAwayCountsAsGoneOnlyAfterAWhile() {
        var filter = LossFilter(lostSeconds: 3)
        XCTAssertNil(filter.take(usable: true, now: 0))
        XCTAssertNil(filter.take(usable: false, now: 1), "gone for a moment is not gone")
        XCTAssertNil(filter.take(usable: false, now: 3.9))
        XCTAssertNil(filter.take(usable: true, now: 4), "back before it counted: nothing was said, nothing to take back")
        XCTAssertNil(filter.take(usable: false, now: 10))
        XCTAssertEqual(filter.take(usable: false, now: 13), false, "gone for three seconds")
        XCTAssertNil(filter.take(usable: false, now: 20), "said once")
        XCTAssertEqual(filter.take(usable: true, now: 21), true, "back at once")
        XCTAssertNil(filter.take(usable: true, now: 22))

        var atOnce = LossFilter(lostSeconds: 0)
        XCTAssertEqual(atOnce.take(usable: false, now: 0), false)
    }

    func testThePhonesNetworkIsReadWithNoNamesInIt() async throws {
        let watcher = PathWatcher()
        watcher.start()
        let seen = await waitUntil(seconds: 5) { watcher.snapshot != nil }
        XCTAssertTrue(seen, "the system did not report the network")
        let now = try XCTUnwrap(watcher.snapshot)
        report("network: \(now.summary), changes \(watcher.changes)")
        XCTAssertFalse(now.summary.isEmpty)
        XCTAssertEqual(PathSnapshot().summary, "no network")
        XCTAssertEqual(PathSnapshot(usable: true, wifi: true, tunnel: true).summary, "Wi-Fi + tunnel")
        watcher.stop()
    }

    // MARK: - The brain's helpers

    func testTheBrainIsToldToGetReadyOnceAndTheLoopGetsThatAnswer() async throws {
        let recorder = EventRecorder()
        let inner = FakeBrain(recorder: recorder)
        let brain = WarmBrain(inner)
        brain.warm(session: "s1")
        brain.warm(session: "s1")
        let first = try await brain.start(session: "s1", resume: nil)
        XCTAssertEqual(inner.starts.count, 1, "one call, however often it was asked for")
        XCTAssertNotNil(first.brain)
        // A later start (the brain did not answer the first time, or another session) is a call of its own.
        _ = try await brain.start(session: "s1", resume: nil)
        XCTAssertEqual(inner.starts.count, 2)

        // A session that did not come about: what was begun is ended.
        let other = FakeBrain(recorder: recorder)
        let cooled = WarmBrain(other)
        cooled.warm(session: "s2")
        await cooled.cool()
        XCTAssertEqual(other.starts.count, 1)
        XCTAssertEqual(other.ends, 1)
        await cooled.cool()
        XCTAssertEqual(other.ends, 1)
    }

    func testTheStandInGuideAnswersOnThePhoneAndNeverSaysTheKeyWord() async throws {
        let brain = StandInBrain()
        let start = try await brain.start(session: "s", resume: nil)
        XCTAssertEqual(start.brain, "stand-in")
        func answer(_ request: AskRequest) async throws -> (text: String, events: [BrainEvent]) {
            var events: [BrainEvent] = []
            var text = ""
            for try await event in brain.ask(request) {
                events.append(event)
                if case .text(let piece) = event { text += piece }
            }
            return (text, events)
        }
        let plain = try await answer(AskRequest(session: "s", text: "what is this part", kind: .question))
        XCTAssertEqual(plain.events.first, .meta(.none), "the state comes before any text")
        XCTAssertTrue(plain.text.contains("I heard: what is this part."))
        XCTAssertTrue(plain.text.contains("No picture came with it."))
        if case .done = plain.events.last {} else { XCTFail("the answer did not end with done") }

        let pictured = try await answer(
            AskRequest(session: "s", text: "look", kind: .command, command: .look, image: Data(count: 4096)))
        XCTAssertTrue(pictured.text.contains("A picture came with it, 4 kilobytes."))

        let passage = try await answer(AskRequest(session: "s", text: StandInBrain.passageRequest, kind: .question))
        XCTAssertEqual(passage.events.filter { if case .text = $0 { return true } else { return false } }.count, StandInBrain.passage.count)
        let matcher = KeyWordMatcher(settings: SpotterSettings())
        for sentence in StandInBrain.passage + [plain.text, pictured.text] {
            XCTAssertNil(matcher.match(in: sentence), "the guide must never say the key word: \(sentence)")
        }
        let health = try await brain.health()
        XCTAssertEqual(health.brain, "stand-in")
    }
}
