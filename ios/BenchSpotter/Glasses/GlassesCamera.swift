import CoreMedia
import Foundation
import MWDATCamera
import MWDATCore
import SpotterCore
import Synchronization

/// The camera of the glasses, as the rest of the app sees it: the newest frame of the stream, and stills.
///
/// The kit has no "latest frame" call, so this keeps its own: every frame is decoded as it arrives and the
/// newest picture is kept, with the moment it arrived. Nothing here runs on the main thread.
///
/// `GlassesLink` owns one of these and gives it the kit's camera when a session has one.
final class GlassesCamera: Sendable {

    /// Numbers for the screen and the first run. No picture.
    struct Facts: Sendable, Equatable {
        /// Frames that arrived since the camera was attached.
        var frames = 0
        /// How many of them became a picture.
        var decoded = 0
        /// The size of the newest picture.
        var width = 0
        var height = 0
        /// Seconds since the newest frame arrived. `nil` before the first one.
        var frameAge: TimeInterval?
        /// The size in bytes of the newest compressed frame.
        var frameBytes = 0
        /// The decoder's status for the newest frame: 0 is good.
        var decoderStatus: Int32 = 0
        /// The newest still, as it came from the glasses, before the phone made it smaller: its size in
        /// pixels and in bytes. Zero before the first one.
        var stillWidth = 0
        var stillHeight = 0
        var stillBytes = 0
        /// The same for the newest full photo.
        var photoWidth = 0
        var photoHeight = 0
        var photoBytes = 0
    }

    private struct State: Sendable {
        var stream: MWDATCamera.Stream?
        var tokens: ListenerTokenBag?
        var decode = true
        var latest: DecodedPixels?
        var latestAt: ContinuousClock.Instant?
        var arrivedAt: ContinuousClock.Instant?
        var facts = Facts()
        var waiter: CheckedContinuation<Result<Data, PictureError>, Never>?
        var waiterID = 0
        /// Stills that were given up on and may still arrive. Each is dropped when it does. An entry is
        /// forgotten after this moment: by then the kit has either delivered or failed.
        var abandoned: [ContinuousClock.Instant] = []
    }

    private let state = Mutex(State())
    private let decoder = FrameDecoder()
    private let config: GlassesConfig

    init(config: GlassesConfig = GlassesConfig()) {
        self.config = config
    }

    // MARK: For GlassesLink

    /// Starts taking frames and stills from the kit's camera. Call it before the stream is started: the kit
    /// does not repeat what it already sent.
    func attach(_ camera: Camera, decode: Bool) {
        let tokens = ListenerTokenBag()
        let stream = camera.stream
        decoder.reset()
        state.withLock { state in
            state.stream = stream
            state.tokens = tokens
            state.decode = decode
            state.latest = nil
            state.latestAt = nil
            state.arrivedAt = nil
            state.facts = Facts()
        }
        stream.videoFramePublisher.listen { [weak self] frame in
            self?.take(frame)
        }.store(in: tokens)
        stream.photoDataPublisher.listen { [weak self] photo in
            self?.stillArrived(.success(photo.data))
        }.store(in: tokens)
        stream.errorPublisher.listen { [weak self] error in
            if error == .photoCaptureFailed { self?.stillArrived(.failure(.failed("the glasses could not take the still"))) }
        }.store(in: tokens)
    }

    /// The camera is gone. The newest frame is dropped with it: it must never be handed out later as if new.
    func detach() async {
        let (tokens, waiter) = state.withLock { state in
            let tokens = state.tokens
            let waiter = state.waiter
            state.stream = nil
            state.tokens = nil
            state.latest = nil
            state.latestAt = nil
            state.arrivedAt = nil
            state.waiter = nil
            state.abandoned = []
            return (tokens, waiter)
        }
        waiter?.resume(returning: .failure(.cameraOff))
        await tokens?.cancelAll()
        decoder.reset()
    }

    var isAttached: Bool {
        state.withLock { $0.stream != nil }
    }

    // MARK: Frames

    private func take(_ frame: VideoFrame) {
        let now = ContinuousClock.now
        let sample = frame.sampleBuffer
        let bytes = CMSampleBufferGetDataBuffer(sample).map { CMBlockBufferGetDataLength($0) } ?? 0
        let wanted = state.withLock { state in
            state.facts.frames += 1
            state.facts.frameBytes = bytes
            state.arrivedAt = now
            return state.decode
        }
        guard wanted else { return }
        // Every frame goes through the decoder, in the order it came.
        let pixels = decoder.decode(sample)
        let status = decoder.lastStatus
        state.withLock { state in
            state.facts.decoderStatus = status
            guard let pixels else { return }
            state.latest = pixels
            state.latestAt = now
            state.facts.decoded += 1
            state.facts.width = pixels.width
            state.facts.height = pixels.height
        }
    }

    var facts: Facts {
        state.withLock { state in
            var facts = state.facts
            facts.frameAge = state.arrivedAt.map { Self.seconds(from: $0) }
            return facts
        }
    }

    /// The newest frame as JPEG data, no larger than `maxSide` on its long side.
    ///
    /// It refuses a frame older than `maxAge` seconds (`GlassesConfig.maxFrameAgeSeconds` when not given):
    /// a paused or stalled stream must not pass off an old view as what the wearer is looking at now.
    func frameJPEG(maxSide: Int, maxAge: TimeInterval? = nil) throws(PictureError) -> Data {
        let (attached, decoding, pixels, at) = state.withLock { ($0.stream != nil, $0.decode, $0.latest, $0.latestAt) }
        guard attached else { throw .cameraOff }
        guard decoding else { throw .failed("this session does not decode frames") }
        guard let pixels, let at else { throw .notReady }
        let age = Self.seconds(from: at)
        if age > (maxAge ?? config.maxFrameAgeSeconds) { throw .stale(seconds: age) }
        guard let data = PictureTools.jpeg(from: pixels, maxSide: maxSide, quality: config.jpegQuality), !data.isEmpty
        else { throw .failed("the frame could not be made into a JPEG") }
        return data
    }

    // MARK: Stills

    /// A still from the running stream, as JPEG data no larger than `maxSide`. One at a time.
    ///
    /// The glasses take one still at a time, and a result does not say which request it belongs to. So when
    /// an earlier asker gave up, this waits for that still to land (and drops it) before it asks for its own.
    func still(maxSide: Int, timeout: TimeInterval? = nil) async throws(PictureError) -> Data {
        let limit = timeout ?? config.stillWaitSeconds
        let begin: (stream: MWDATCamera.Stream?, busy: Bool) = state.withLock { ($0.stream, $0.waiter != nil) }
        guard let stream = begin.stream, stream.state == .streaming else { throw .cameraOff }
        guard !begin.busy else { throw .failed("another still is being taken") }
        guard !Task.isCancelled, await waitUntil(seconds: limit, { self.noStillIsOnItsWay }) else { throw .timedOut }

        let timer = Slot<Task<Void, Never>>()
        let id = Slot<Int>()
        let result: Result<Data, PictureError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let mine: Int? = state.withLock { state in
                    guard state.waiter == nil else { return nil }
                    state.waiterID += 1
                    state.waiter = continuation
                    return state.waiterID
                }
                guard let mine else {
                    continuation.resume(returning: .failure(.failed("another still is being taken")))
                    return
                }
                id.put(mine)
                // False means the glasses did not start a capture: nothing will arrive.
                guard stream.capturePhoto(format: .jpeg) else {
                    refused(mine)
                    return
                }
                timer.put(
                    Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(Int(limit * 1000)))
                        guard !Task.isCancelled else { return }
                        self?.finish(mine, with: .failure(.timedOut), abandon: true)
                    })
                if Task.isCancelled { finish(mine, with: .failure(.timedOut), abandon: true) }
            }
        } onCancel: {
            // The asker gave up. The still may still arrive: it is then dropped, not kept for the next asker.
            if let mine = id.value { finish(mine, with: .failure(.timedOut), abandon: true) }
        }
        timer.value?.cancel()

        let file = try result.get()
        noteArrival(of: file, photo: false)
        guard let data = PictureTools.jpeg(from: file, maxSide: maxSide, quality: config.jpegQuality), !data.isEmpty
        else { throw .failed("the still is not a picture") }
        return data
    }

    /// Writes down how large a still or a photo was when it came from the glasses. Numbers only.
    func noteArrival(of file: Data, photo: Bool) {
        let size = PictureTools.size(of: file) ?? (0, 0)
        state.withLock { state in
            if photo {
                state.facts.photoWidth = size.width
                state.facts.photoHeight = size.height
                state.facts.photoBytes = file.count
            } else {
                state.facts.stillWidth = size.width
                state.facts.stillHeight = size.height
                state.facts.stillBytes = file.count
            }
        }
    }

    /// False while a still that was given up on has neither arrived nor run out of time.
    private var noStillIsOnItsWay: Bool {
        state.withLock { state in
            let now = ContinuousClock.now
            state.abandoned.removeAll { $0 <= now }
            return state.abandoned.isEmpty
        }
    }

    /// The glasses did not start a capture for asker `id`. Nothing will arrive for it.
    private func refused(_ id: Int) {
        let waiter: CheckedContinuation<Result<Data, PictureError>, Never>? = state.withLock { state in
            guard state.waiterID == id, let waiter = state.waiter else {
                // The asker gave up in the same instant and was written down as "on its way". It is not.
                if !state.abandoned.isEmpty { state.abandoned.removeLast() }
                return nil
            }
            state.waiter = nil
            return waiter
        }
        waiter?.resume(returning: .failure(.failed("the glasses refused to take a still")))
    }

    /// Ends the wait of asker `id`, if it is still waiting.
    private func finish(_ id: Int, with result: Result<Data, PictureError>, abandon: Bool) {
        let waiter: CheckedContinuation<Result<Data, PictureError>, Never>? = state.withLock { state in
            guard state.waiterID == id, let waiter = state.waiter else { return nil }
            state.waiter = nil
            if abandon { state.abandoned.append(ContinuousClock.now + .seconds(12)) }
            return waiter
        }
        waiter?.resume(returning: result)
    }

    /// The kit delivered a still, or said that one failed. Results carry no name, so they are matched in order:
    /// first to the stills that were given up on, then to the asker who is waiting.
    private func stillArrived(_ result: Result<Data, PictureError>) {
        let waiter: CheckedContinuation<Result<Data, PictureError>, Never>? = state.withLock { state in
            let now = ContinuousClock.now
            state.abandoned.removeAll { $0 <= now }
            if !state.abandoned.isEmpty {
                state.abandoned.removeFirst()
                return nil
            }
            let waiter = state.waiter
            state.waiter = nil
            return waiter
        }
        waiter?.resume(returning: result)
    }

    private static func seconds(from instant: ContinuousClock.Instant) -> TimeInterval {
        let passed = instant.duration(to: .now).components
        return Double(passed.seconds) + Double(passed.attoseconds) / 1e18
    }
}
