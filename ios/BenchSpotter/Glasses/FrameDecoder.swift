import CoreMedia
import CoreVideo
import Foundation
import Synchronization
import VideoToolbox

/// Turns the compressed frames of the camera stream into pictures.
///
/// The stream is HEVC, because that is the only kind the kit keeps sending while the app is in the
/// background. A frame of HEVC is built on the frames before it, so every frame has to go through here, in
/// order, even when only the newest picture is wanted.
///
/// The decoding is done in software. The phone takes a hardware decoder away from an app that leaves the
/// foreground, and this app spends its life in a pocket.
final class FrameDecoder: Sendable {
    private struct State: @unchecked Sendable {
        var session: VTDecompressionSession?
        var waitingForKeyframe = true
        var failuresInARow = 0
        var lastStatus: OSStatus = noErr
    }

    private let state = Mutex(State())

    /// How many frames in a row may fail before the decoder starts again from the next keyframe.
    private let patience = 3

    deinit {
        state.withLock { state in
            if let session = state.session { VTDecompressionSessionInvalidate(session) }
            state.session = nil
        }
    }

    /// The status of the last frame: 0 when it was decoded.
    var lastStatus: OSStatus {
        state.withLock { $0.lastStatus }
    }

    /// Forgets the stream so far. The next picture comes from the next keyframe.
    func reset() {
        state.withLock { state in
            if let session = state.session { VTDecompressionSessionInvalidate(session) }
            state.session = nil
            state.waitingForKeyframe = true
            state.failuresInARow = 0
        }
    }

    /// The picture in this frame, or `nil` when there is none yet: the frame could not be decoded, or the
    /// decoder is still waiting for a keyframe.
    func decode(_ sample: CMSampleBuffer) -> DecodedPixels? {
        // A frame that is not compressed needs no decoding.
        if let ready = CMSampleBufferGetImageBuffer(sample) { return DecodedPixels(buffer: ready) }
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return nil }

        return state.withLock { state -> DecodedPixels? in
            if let old = state.session, !VTDecompressionSessionCanAcceptFormatDescription(old, formatDescription: format) {
                // The glasses changed the size of the stream.
                VTDecompressionSessionInvalidate(old)
                state.session = nil
                state.waitingForKeyframe = true
            }
            if state.session == nil {
                state.session = Self.makeSession(for: format)
                state.failuresInARow = 0
            }
            guard let session = state.session else {
                state.lastStatus = kVTVideoDecoderNotAvailableNowErr
                return nil
            }
            if state.waitingForKeyframe {
                guard Self.isKeyframe(sample) else { return nil }
                state.waitingForKeyframe = false
            }

            // The handler is `@Sendable`, so the picture comes out through a box of its own.
            let out = Slot<DecodedPixels>()
            var info = VTDecodeInfoFlags()
            // No "asynchronous" flag: the handler has run by the time the call returns.
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: &info) {
                status, _, image, _, _ in
                if status == noErr, let image { out.put(DecodedPixels(buffer: image)) }
            }
            state.lastStatus = status
            let pixels = out.value
            if status == noErr, pixels != nil {
                state.failuresInARow = 0
                return pixels
            }
            state.failuresInARow += 1
            if state.failuresInARow >= patience {
                VTDecompressionSessionInvalidate(session)
                state.session = nil
                state.waitingForKeyframe = true
            }
            return nil
        }
    }

    /// A frame is a keyframe unless it says that it depends on others.
    static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
        guard
            let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
            let first = all.first
        else { return true }
        return !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
    }

    private static func makeSession(for format: CMFormatDescription) -> VTDecompressionSession? {
        let decoder: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false]
        let output: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: format, decoderSpecification: decoder as CFDictionary,
            imageBufferAttributes: output as CFDictionary, outputCallback: nil, decompressionSessionOut: &session)
        return status == noErr ? session : nil
    }
}
