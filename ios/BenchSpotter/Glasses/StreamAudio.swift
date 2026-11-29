import AVFAudio
import CoreMedia
import Foundation
import MWDATCamera
import MWDATCore
import SpotterCore
import Synchronization

/// One piece of the microphones' sound, as it came on the camera stream.
///
/// `AVAudioPCMBuffer` is not `Sendable`. This one is a private copy that nothing writes to after it was made,
/// so it may be handed from one task to another.
struct StreamAudioBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    /// When it arrived, in seconds on the session's clock (`SpotterClock.now()`).
    let time: TimeInterval
    /// Its place in the stream, in seconds on the glasses' own clock. `nil` when the glasses gave none.
    let streamSeconds: Double?

    /// The sample rate, the number of channels and the kind of samples. Read it from every buffer: the
    /// glasses say what they send, and it need not be what was asked for.
    var format: AVAudioFormat { buffer.format }
    var frames: Int { Int(buffer.frameLength) }
}

/// The microphones' sound that rides on the camera stream (beta in the kit), for the "stream" hearing set-up.
///
/// It hands the sound on as it comes, with its format. Whoever recognises speech in it converts it to what
/// the recogniser wants. The sound stops whenever the stream stops: on a pause and during a full photo.
///
/// `GlassesLink` owns one of these (`link.audio`). The simulated glasses cannot send sound at all.
final class StreamAudio: Sendable {
    private struct State: Sendable {
        var tokens: ListenerTokenBag?
        var buffers = 0
        var sampleRate = 0.0
        var channels = 0
    }

    private let state = Mutex(State())
    private let sound = Broadcast<StreamAudioBuffer>()
    private let loudness = Broadcast<AudioLevel>()
    private let clock: any SpotterClock

    init(clock: any SpotterClock = SystemClock()) {
        self.clock = clock
    }

    /// The sound from now on. Old pieces are dropped when the reader falls more than about two seconds behind.
    func buffers() -> AsyncStream<StreamAudioBuffer> {
        sound.stream(keeping: .bufferingNewest(64))
    }

    /// How loud each piece is, for `TranscriptSource.audioLevels()`.
    func levels() -> AsyncStream<AudioLevel> {
        loudness.stream(keeping: .bufferingNewest(64))
    }

    /// True while the stream is set up to carry sound.
    var isOn: Bool {
        state.withLock { $0.tokens != nil }
    }

    /// How many pieces have arrived, and the format of the last one. For the first run screen.
    var facts: (buffers: Int, sampleRate: Double, channels: Int) {
        state.withLock { ($0.buffers, $0.sampleRate, $0.channels) }
    }

    // MARK: For GlassesLink

    func attach(_ stream: MWDATCamera.Stream) {
        let tokens = ListenerTokenBag()
        state.withLock { state in
            state.tokens = tokens
            state.buffers = 0
        }
        stream.audioFramePublisher.listen { [weak self] frame in
            let seconds = frame.presentationTimeStamp.isNumeric ? frame.presentationTimeStamp.seconds : nil
            self?.take(frame.pcmBuffer, streamSeconds: seconds)
        }.store(in: tokens)
    }

    func detach() async {
        let tokens = state.withLock { state in
            let tokens = state.tokens
            state.tokens = nil
            return tokens
        }
        await tokens?.cancelAll()
    }

    /// Takes one piece of sound. The kit's listener calls this; so does a test, with sound it made itself.
    func take(_ buffer: AVAudioPCMBuffer, streamSeconds: Double? = nil) {
        guard buffer.frameLength > 0, let copy = Self.copy(buffer) else { return }
        let now = clock.now()
        state.withLock { state in
            state.buffers += 1
            state.sampleRate = copy.format.sampleRate
            state.channels = Int(copy.format.channelCount)
        }
        loudness.send(AudioLevel(db: Self.level(of: copy), time: now))
        sound.send(StreamAudioBuffer(buffer: copy, time: now, streamSeconds: streamSeconds))
    }

    /// How loud a buffer is, in decibels relative to full scale. Its first channel is enough.
    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        let count = Int(buffer.frameLength)
        let step = buffer.format.isInterleaved ? Int(buffer.format.channelCount) : 1
        if let floats = buffer.floatChannelData {
            return AudioLevel.db(of: stride(from: 0, to: count * step, by: step).lazy.map { floats[0][$0] })
        }
        if let ints = buffer.int16ChannelData {
            return AudioLevel.db(of: stride(from: 0, to: count * step, by: step).lazy.map { ints[0][$0] })
        }
        return -120
    }

    /// A copy that belongs to nobody else. The kit may use its own buffer again.
    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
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
}
