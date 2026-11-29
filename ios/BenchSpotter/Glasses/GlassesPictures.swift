import Foundation
import SpotterCore

/// The glasses' camera as SpotterCore's `PictureSource`: the picture that goes with a question.
///
/// Three ways, chosen by the request (README, "The picture"):
///
/// | Way | What it is | When there is no fresh picture |
/// |---|---|---|
/// | `frame` | The newest frame of the running stream, decoded on the phone. | Throws `notReady` before the first frame, `stale` when the newest frame is older than `GlassesConfig.maxFrameAgeSeconds` (2 seconds), `cameraOff` with no session. |
/// | `still` | A still taken from the running stream at that moment. | Throws `cameraOff` when the stream is not running, `timedOut` or `failed` when the glasses do not deliver. |
/// | full photo | A full-size photo (`fullPhoto` in the request). The stream stops for it and is started again. | Throws; the stream is brought back either way. |
///
/// Every picture is JPEG, no larger than the request's `maxSide` on its long side. It never hands out an old
/// picture as if it were new: when the asker has given up (the loop waits `pictureWaitSeconds`), a still or a
/// photo that arrives late is dropped.
struct GlassesPictures: PictureSource {
    let link: GlassesLink

    func latestPicture(_ request: PictureRequest) async throws -> Data {
        if request.fullPhoto {
            return try await fullPhoto(maxSide: request.maxSide)
        }
        switch request.way {
        case .frame:
            return try link.camera.frameJPEG(maxSide: request.maxSide)
        case .still:
            return try await link.camera.still(maxSide: request.maxSide)
        }
    }

    /// The photo is taken in a task of its own. Once begun it has to run to its end, because its last part
    /// starts the camera stream again. An asker who stops waiting gets `timedOut` at once, and the work goes on.
    private func fullPhoto(maxSide: Int) async throws(PictureError) -> Data {
        let link = self.link
        let work = Task { () async -> Result<Data, PictureError> in
            do throws(PictureError) {
                return .success(try await link.fullPhoto(maxSide: maxSide))
            } catch {
                return .failure(error)
            }
        }
        let answer = Slot<FirstAnswer<Result<Data, PictureError>>>()
        let result: Result<Data, PictureError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let first = FirstAnswer(continuation)
                answer.put(first)
                Task { first.give(await work.value) }
                if Task.isCancelled { first.give(.failure(.timedOut)) }
            }
        } onCancel: {
            answer.value?.give(.failure(.timedOut))
        }
        return try result.get()
    }
}
