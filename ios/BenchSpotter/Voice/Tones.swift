import AVFAudio
import Foundation
import SpotterCore

/// One note of a tone.
struct ToneNote: Sendable, Equatable {
    /// The pitch, in hertz. 0 is a gap.
    var hertz: Double
    var seconds: Double
    /// How loud against the other notes, 0 to 1.
    var level = 1.0
    /// A rough sound (the pitch with two overtones) in place of a clean one.
    var rough = false

    static func gap(_ seconds: Double) -> ToneNote {
        ToneNote(hertz: 0, seconds: seconds)
    }
}

/// The six tones of requirement R6, as notes. They are made in code: the app carries no sound files.
///
/// Nobody looks at a screen at the bench, so each tone has a shape of its own that can be told from the
/// others with eyes closed: how many notes, and whether they rise, fall or repeat.
///
/// | Tone | Sounds like | Notes |
/// |---|---|---|
/// | listening | Two notes going up. | 660 Hz, then 990 Hz |
/// | heard | One short high blip. | 1320 Hz |
/// | working | Two soft, very short ticks. | 520 Hz twice |
/// | error | One long low buzz. | 196 Hz, rough |
/// | connection lost | The same note three times, like a busy line. | 480 Hz three times |
/// | ended | Three notes going down, the last one long. | 880, 660, 440 Hz |
///
/// Every pitch, with its overtones, is below 1400 Hz, so a tone survives the narrow Bluetooth voice link.
enum ToneShapes {
    static func notes(for tone: Tone) -> [ToneNote] {
        switch tone {
        case .listening:
            return [ToneNote(hertz: 660, seconds: 0.09), ToneNote(hertz: 990, seconds: 0.13)]
        case .heard:
            return [ToneNote(hertz: 1320, seconds: 0.07)]
        case .working:
            return [
                ToneNote(hertz: 520, seconds: 0.05, level: 0.6), .gap(0.07), ToneNote(hertz: 520, seconds: 0.05, level: 0.6),
            ]
        case .error:
            return [ToneNote(hertz: 196, seconds: 0.38, rough: true)]
        case .connectionLost:
            return [
                ToneNote(hertz: 480, seconds: 0.11), .gap(0.09), ToneNote(hertz: 480, seconds: 0.11), .gap(0.09),
                ToneNote(hertz: 480, seconds: 0.11),
            ]
        case .ended:
            return [
                ToneNote(hertz: 880, seconds: 0.11), ToneNote(hertz: 660, seconds: 0.11), ToneNote(hertz: 440, seconds: 0.30),
            ]
        }
    }

    /// How long a tone lasts, in seconds.
    static func seconds(of tone: Tone) -> Double {
        notes(for: tone).reduce(0) { $0 + $1.seconds }
    }

    /// The tones that must have been heard before anything follows them: a sentence comes after "error" and
    /// "connection lost", and the sound is switched off after "ended". The others are short and nothing waits
    /// for them, so a question is not held up by its own "heard" blip.
    static func isWaitedFor(_ tone: Tone) -> Bool {
        tone == .error || tone == .connectionLost || tone == .ended
    }
}

/// Turns the notes into sound.
enum ToneFactory {
    /// One tone as samples between -1 and 1, one channel.
    ///
    /// Each note fades in and out over 6 milliseconds, so there is no click at its edges.
    static func samples(for tone: Tone, sampleRate: Double, volume: Double = 0.35) -> [Float] {
        var out: [Float] = []
        let edge = max(1, Int(0.006 * sampleRate))
        for note in ToneShapes.notes(for: tone) {
            let count = Int((note.seconds * sampleRate).rounded())
            guard note.hertz > 0 else {
                out.append(contentsOf: repeatElement(0, count: count))
                continue
            }
            for index in 0..<count {
                let time = Double(index) / sampleRate
                var value = sin(2 * .pi * note.hertz * time)
                if note.rough {
                    // The third and fifth overtones make the note rough, and let small speakers carry it.
                    value += sin(2 * .pi * note.hertz * 3 * time) / 3 + sin(2 * .pi * note.hertz * 5 * time) / 5
                    value /= 1.2
                }
                var fade = 1.0
                if index < edge { fade = 0.5 - 0.5 * cos(.pi * Double(index) / Double(edge)) }
                if index >= count - edge { fade = min(fade, 0.5 - 0.5 * cos(.pi * Double(count - 1 - index) / Double(edge))) }
                out.append(Float(value * fade * note.level * volume))
            }
        }
        return out
    }

    /// One tone as a buffer the audio engine can play.
    static func buffer(for tone: Tone, format: AVAudioFormat, volume: Double = 0.35) -> AVAudioPCMBuffer? {
        let samples = samples(for: tone, sampleRate: format.sampleRate, volume: volume)
        return buffer(of: samples, format: format)
    }

    /// One second of sound that cannot be heard, for keeping the app awake (`VoiceSettings.silenceKeepsAwake`).
    /// It is not all zeros: a link that is sent nothing at all may close.
    static func quiet(format: AVAudioFormat, levelDb: Double) -> AVAudioPCMBuffer? {
        let count = Int(format.sampleRate)
        let peak = pow(10, min(levelDb, -40) / 20)
        var seed: UInt32 = 12345
        let samples = (0..<count).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float((Double(seed >> 8) / Double(1 << 24) * 2 - 1) * peak)
        }
        return buffer(of: samples, format: format)
    }

    private static func buffer(of samples: [Float], format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channels = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for channel in 0..<Int(format.channelCount) {
            samples.withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                channels[channel].update(from: base, count: samples.count)
            }
        }
        return buffer
    }
}
