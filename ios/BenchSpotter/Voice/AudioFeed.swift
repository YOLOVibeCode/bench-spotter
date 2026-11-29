import AVFAudio
import Foundation
import SpotterCore

/// Where the iPhone's recogniser gets its sound: from the microphones' sound on the camera stream (the
/// "stream" hearing set-up) or from the Bluetooth microphone (the "headset" set-up). The recogniser does not
/// know which.
struct AudioFeed: Sendable {
    /// A short name for the screen: "stream" or "microphone".
    var name: String
    /// The sound from now on, a piece at a time, each with its own format.
    var buffers: @Sendable () -> AsyncStream<StreamAudioBuffer>
    /// How loud each piece is. SpotterCore hears the end of a question in these.
    var levels: @Sendable () -> AsyncStream<AudioLevel>

    /// The microphones' sound that rides on the glasses' camera stream.
    static func glassesStream(_ audio: StreamAudio) -> AudioFeed {
        AudioFeed(name: "stream", buffers: { audio.buffers() }, levels: { audio.levels() })
    }
}

/// Small tools for sound buffers.
enum AudioBuffers {
    /// A copy that belongs to nobody else. The audio engine uses its own buffer again after the tap returns.
    static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let sourceData = source.mData, let targetData = target.mData else { continue }
            memcpy(targetData, sourceData, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return copy
    }

    /// A format in a few words, for the screen: "16000 Hz, 1 channel, Int16".
    static func describe(_ format: AVAudioFormat) -> String {
        let kind: String
        switch format.commonFormat {
        case .pcmFormatFloat32: kind = "Float32"
        case .pcmFormatFloat64: kind = "Float64"
        case .pcmFormatInt16: kind = "Int16"
        case .pcmFormatInt32: kind = "Int32"
        default: kind = "other"
        }
        let channels = format.channelCount == 1 ? "1 channel" : "\(format.channelCount) channels"
        return "\(Int(format.sampleRate)) Hz, \(channels), \(kind)"
    }
}

/// Brings sound to the format a recogniser wants. A tap gives 48 kHz or 16 kHz or 8 kHz, as floating-point
/// numbers; Apple's recogniser wants 16 kHz whole numbers and converts nothing itself.
///
/// One of these belongs to the one task that feeds the recogniser.
final class BufferConverter {
    enum Problem: Error {
        case cannotConvert(from: String, to: String)
    }

    let target: AVAudioFormat
    private var converter: AVAudioConverter?

    init(target: AVAudioFormat) {
        self.target = target
    }

    func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if buffer.format == target { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            // The format changes when the sound's route changes. A new converter then.
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.primeMethod = .none  // no silence put in between the pieces
        }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw Problem.cannotConvert(from: AudioBuffers.describe(buffer.format), to: AudioBuffers.describe(target))
        }
        var given = false
        var failure: NSError?
        let status = converter.convert(to: out, error: &failure) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            throw failure ?? Problem.cannotConvert(from: AudioBuffers.describe(buffer.format), to: AudioBuffers.describe(target))
        }
        return out
    }
}

/// Why the iPhone cannot listen.
enum HearingProblem: Error, Sendable, Equatable, CustomStringConvertible {
    /// This recogniser is not on this phone, or not for this language.
    case unavailable(String)
    /// The owner has not allowed speech recognition for the app.
    case notAllowed
    /// None of the recognisers that were tried could start. Each one's reason is in the list.
    case noneStarted([String])

    var description: String {
        switch self {
        case .unavailable(let why): return why
        case .notAllowed: return "speech recognition is not allowed for this app"
        case .noneStarted(let reasons): return reasons.joined(separator: "; ")
        }
    }
}
