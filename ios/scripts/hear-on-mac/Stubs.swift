import AVFAudio
import Foundation
import SpotterCore
import Synchronization

// Stand-ins for the two types of the glasses layer that the voice layer's files name. On the Mac there is no
// glasses layer; the sound comes from files.
struct StreamAudioBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let time: TimeInterval
    let streamSeconds: Double?
}

final class Broadcast<Value: Sendable>: Sendable {
    private let listeners = Mutex<[UUID: AsyncStream<Value>.Continuation]>([:])
    func stream(keeping policy: AsyncStream<Value>.Continuation.BufferingPolicy = .unbounded) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: policy)
        let id = UUID()
        listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.listeners.withLock { $0[id] = nil } }
        return stream
    }
    func send(_ value: Value) {
        let all = listeners.withLock { Array($0.values) }
        for listener in all { listener.yield(value) }
    }
    func finish() {
        let all = listeners.withLock { l in let a = Array(l.values); l = [:]; return a }
        for listener in all { listener.finish() }
    }
}

final class StreamAudio: Sendable {
    let sound = Broadcast<StreamAudioBuffer>()
    let loudness = Broadcast<AudioLevel>()
    func buffers() -> AsyncStream<StreamAudioBuffer> { sound.stream(keeping: .bufferingNewest(64)) }
    func levels() -> AsyncStream<AudioLevel> { loudness.stream(keeping: .bufferingNewest(64)) }
    static func level(of buffer: AVAudioPCMBuffer) -> Double {
        let count = Int(buffer.frameLength)
        if let floats = buffer.floatChannelData { return AudioLevel.db(of: (0..<count).lazy.map { floats[0][$0] }) }
        if let ints = buffer.int16ChannelData { return AudioLevel.db(of: (0..<count).lazy.map { ints[0][$0] }) }
        return -120
    }
}
