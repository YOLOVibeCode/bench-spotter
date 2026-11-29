import AVFAudio
import SpotterCore
import XCTest

@testable import BenchSpotter

/// The microphones' sound on the camera stream, for the "stream" hearing set-up.
///
/// Simulated glasses cannot send sound, so the sound here is made by the test and handed to `StreamAudio`
/// the way the kit's listener hands it over.
final class AudioTests: GlassesTestCase {

    private func tone(_ format: AVAudioFormat, frames: Int, amplitude: Float) throws -> AVAudioPCMBuffer {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            let sample = amplitude * sin(2 * .pi * 440 * Float(frame) / Float(format.sampleRate))
            if let floats = buffer.floatChannelData { floats[0][frame] = sample }
            if let ints = buffer.int16ChannelData { ints[0][frame] = Int16(sample * 32767) }
        }
        return buffer
    }

    func testSoundIsHandedOnWithItsFormatAndItsLevel() async throws {
        let audio = link.audio
        let buffers = Log(audio.buffers())
        let levels = Log(audio.levels())
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
        let loud = try tone(format, frames: 1600, amplitude: 0.5)
        let before = SystemClock().now()

        audio.take(loud, streamSeconds: 1.25)
        let arrived = await buffers.wait { $0.count == 1 }
        XCTAssertTrue(arrived)
        let piece = try XCTUnwrap(buffers.all.first)
        XCTAssertEqual(piece.format.sampleRate, 16000)
        XCTAssertEqual(piece.format.channelCount, 1)
        XCTAssertEqual(piece.format.commonFormat, .pcmFormatFloat32)
        XCTAssertEqual(piece.frames, 1600)
        XCTAssertEqual(piece.streamSeconds, 1.25)
        XCTAssertGreaterThanOrEqual(piece.time, before)

        // The buffer handed on is a copy: the kit may use its own again.
        XCTAssertFalse(piece.buffer === loud)
        loud.floatChannelData?[0][100] = 9
        XCTAssertEqual(try XCTUnwrap(piece.buffer.floatChannelData)[0][100], 0.5 * sin(2 * .pi * 440 * 100 / 16000), accuracy: 0.0001)

        // A sine at half of full scale is 9 decibels below it.
        await levels.wait { $0.count == 1 }
        XCTAssertEqual(try XCTUnwrap(levels.all.first).db, -9.03, accuracy: 0.2)
        XCTAssertTrue(audio.facts == (1, 16000, 1))

        // The glasses may send whole numbers instead. The level reads the same.
        let whole = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: false))
        audio.take(try tone(whole, frames: 4800, amplitude: 0.5))
        await levels.wait { $0.count == 2 }
        XCTAssertEqual(try XCTUnwrap(levels.all.last).db, -9.03, accuracy: 0.2)
        XCTAssertEqual(buffers.all.last?.format.sampleRate, 48000)
        XCTAssertNil(buffers.all.last?.streamSeconds)

        // An empty buffer is nothing.
        let empty = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        audio.take(empty)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(buffers.all.count, 2)
        buffers.stop()
        levels.stop()
    }

    func testSimulatedGlassesAreNotAskedForSound() async throws {
        // Asked for sound, a simulated stream never starts. The link must not ask, and must say why.
        let problems = Log(link.problems())
        try await link.start(GlassesSessionOptions(streamAudio: true))
        let now = await link.status
        XCTAssertEqual(now.session, .running)
        XCTAssertEqual(now.stream, .streaming)
        XCTAssertFalse(now.streamAudio)
        XCTAssertFalse(link.audio.isOn)
        await problems.wait { !$0.isEmpty }
        XCTAssertEqual(problems.all.map(\.code), ["stream_audio_unavailable"])
        problems.stop()
    }

    func testTheSessionOptionsFollowTheSettings() {
        var settings = SpotterSettings()
        XCTAssertEqual(GlassesSessionOptions(settings: settings), GlassesSessionOptions(decodeFrames: true, streamAudio: false))
        settings.hearing = .stream
        settings.pictureWay = .still
        XCTAssertEqual(GlassesSessionOptions(settings: settings), GlassesSessionOptions(decodeFrames: false, streamAudio: true))
        settings.hearing = .headset
        XCTAssertFalse(GlassesSessionOptions(settings: settings).streamAudio)
    }
}

/// The configuration by itself. No glasses.
final class GlassesConfigTests: XCTestCase {

    func testOddNumbersAreMovedToWhatTheGlassesOffer() {
        var config = GlassesConfig()
        XCTAssertEqual(config.nearestFrameRate, 7)
        config.frameRate = 1
        XCTAssertEqual(config.nearestFrameRate, 2)
        config.frameRate = 20
        XCTAssertEqual(config.nearestFrameRate, 24)
        config.frameRate = 500
        XCTAssertEqual(config.nearestFrameRate, 30)
        config.streamAudioSampleRate = 8000
        XCTAssertEqual(config.nearestAudioSampleRate, 16000)
        config.streamAudioSampleRate = 47000
        XCTAssertEqual(config.nearestAudioSampleRate, 48000)
    }

    func testASavedConfigurationLoadsAndKeepsDefaultsForWhatIsMissing() throws {
        var config = GlassesConfig()
        config.frameRate = 2
        config.resolution = .medium
        config.maxFrameAgeSeconds = 3.5
        config.photoSize = .large
        let saved = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(GlassesConfig.self, from: saved), config)

        let old = Data(#"{"frameRate": 15, "somethingFromAnotherBuild": true}"#.utf8)
        let loaded = try JSONDecoder().decode(GlassesConfig.self, from: old)
        XCTAssertEqual(loaded.frameRate, 15)
        XCTAssertEqual(loaded.maxFrameAgeSeconds, GlassesConfig().maxFrameAgeSeconds)
        XCTAssertEqual(loaded.resolution, .high)
    }

    func testEveryProblemHasASentenceAndAName() {
        let all: [GlassesProblem] = [
            .kitFailed("x"), .notRegistered, .noGlasses, .glassesNotReady, .cameraNotAllowed, .microphoneNotAllowed, .tooHot,
            .batteryLow, .glassesNeedUpdate, .folded, .setupOnly, .sessionFailed("x"), .cameraFailed("x"),
            .speechUnavailable("x"), .streamAudioUnavailable("x"), .registrationFailed("x"),
        ]
        XCTAssertEqual(Set(all.map(\.code)).count, all.count)
        for problem in all {
            XCTAssertTrue(problem.say.hasSuffix("."), problem.code)
            XCTAssertFalse(problem.say.contains("x"), "what the kit said is for the screen, not the ear: \(problem.code)")
        }
    }
}
