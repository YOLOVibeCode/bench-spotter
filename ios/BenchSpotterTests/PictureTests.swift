import ImageIO
import SpotterCore
import UIKit
import UniformTypeIdentifiers
import XCTest

@testable import BenchSpotter

/// The picture that goes with a question: the newest frame, a still, and the full photo.
final class PictureTests: GlassesTestCase {

    private var pictures: GlassesPictures { GlassesPictures(link: link) }

    /// Asks until a picture comes: the first frame takes about a second on the simulated glasses.
    private func picture(_ request: PictureRequest, within seconds: TimeInterval = 5) async throws -> Data {
        let pictures = self.pictures
        let found = Slot<Data>()
        let last = Slot<String>()
        await waitUntil(seconds: seconds) {
            do {
                found.put(try await pictures.latestPicture(request))
                return true
            } catch {
                last.put(String(describing: error))
                return false
            }
        }
        return try XCTUnwrap(found.value, "no picture: \(last.value ?? "no error")")
    }

    func testAFrameBecomesAJPEGThatShowsWhatTheGlassesShowed() async throws {
        try await link.start()
        let jpeg = try await picture(PictureRequest(way: .frame, maxSide: 1280))

        XCTAssertTrue(PictureTools.looksLikeJPEG(jpeg))
        let seen = try XCTUnwrap(PictureCheck(jpeg), "the JPEG cannot be read back")
        XCTAssertEqual(seen.width, 720)
        XCTAssertEqual(seen.height, 1280)
        XCTAssertTrue(seen.showsTheBench, "the card and the wires are not where the test picture has them")
        XCTAssertEqual(seen.kind, .feed, "this is not the picture the camera stream was fed")
        let text = try await seen.readText()
        report("frame: \(jpeg.count) bytes, \(seen.width) x \(seen.height), text \(text)")
        XCTAssertTrue(text.contains("STEP 3"), "the text in the picture reads \(text)")

        // Frames keep arriving while this looks, and one may be in the decoder at that very moment: it has
        // been counted as arrived and not yet as decoded. So look until no frame is on its way.
        let camera = link.camera
        let allDecoded = await waitUntil(seconds: 3) {
            let now = camera.facts
            return now.frames > 0 && now.decoded == now.frames
        }
        let facts = link.camera.facts
        report("frame facts: \(facts)")
        XCTAssertGreaterThan(facts.frames, 0)
        XCTAssertTrue(allDecoded, "every frame has to go through the decoder: \(facts.decoded) of \(facts.frames)")
        XCTAssertEqual(facts.decoderStatus, 0)
        XCTAssertLessThan(try XCTUnwrap(facts.frameAge), 1)
    }

    func testAPictureIsNeverLargerThanAsked() async throws {
        try await link.start()
        let jpeg = try await picture(PictureRequest(way: .frame, maxSide: 640))
        let seen = try XCTUnwrap(PictureCheck(jpeg))
        XCTAssertEqual(seen.width, 360)
        XCTAssertEqual(seen.height, 640)
        XCTAssertTrue(seen.showsTheBench)
        XCTAssertEqual(seen.kind, .feed)
    }

    func testAStillFromTheRunningStream() async throws {
        try await link.start()
        let began = ContinuousClock.now
        let jpeg = try await pictures.latestPicture(PictureRequest(way: .still, maxSide: 1280))
        report("still: \(jpeg.count) bytes after \(ContinuousClock.now - began)")

        XCTAssertTrue(PictureTools.looksLikeJPEG(jpeg))
        let seen = try XCTUnwrap(PictureCheck(jpeg))
        // The test still is 1600 x 1200. It has to come down to 1280 on its long side.
        XCTAssertEqual(seen.width, 1280)
        XCTAssertEqual(seen.height, 960)
        XCTAssertTrue(seen.showsTheBench)
        XCTAssertEqual(seen.kind, .still, "this is not the still the glasses were given")
        let text = try await seen.readText()
        XCTAssertTrue(text.contains("STEP 4"), "the text in the picture reads \(text)")

        // A still does not disturb the stream.
        let now = await link.status
        XCTAssertEqual(now.stream, .streaming)
        await events.expect([.sessionStarted])
    }

    func testAStillThatIsSmallEnoughKeepsItsSizeAndIsStillMadeAgain() async throws {
        try await link.start()
        let jpeg = try await pictures.latestPicture(PictureRequest(way: .still, maxSide: 4000))
        let seen = try XCTUnwrap(PictureCheck(jpeg))
        XCTAssertEqual(seen.width, 1600)
        XCTAssertEqual(seen.height, 1200)
        XCTAssertEqual(seen.kind, .still)
        // (That it is made again from its pixels, and so carries nothing the glasses wrote into their file
        // beside the picture, is checked in `PictureToolsTests`: the simulated glasses write no such tags.)
        // What came from the glasses is written down, for the First run's "how large is the still".
        let facts = link.camera.facts
        XCTAssertEqual(facts.stillWidth, 1600)
        XCTAssertEqual(facts.stillHeight, 1200)
        XCTAssertGreaterThan(facts.stillBytes, 10_000)
    }

    func testAStillNeedsNoDecoding() async throws {
        try await link.start(GlassesSessionOptions(decodeFrames: false))
        let jpeg = try await pictures.latestPicture(PictureRequest(way: .still, maxSide: 1280))
        XCTAssertEqual(PictureCheck(jpeg)?.kind, .still)
        // The first frame takes about a second. Wait for it, however long this Mac needs today.
        let camera = link.camera
        let arrived = await waitUntil(seconds: 10) { camera.facts.frames > 0 }
        XCTAssertTrue(arrived, "no frame arrived")
        let facts = link.camera.facts
        XCTAssertGreaterThan(facts.frames, 0)
        XCTAssertEqual(facts.decoded, 0)
        // And the "frame" way says clearly that it cannot work in such a session.
        do {
            _ = try await pictures.latestPicture(PictureRequest(way: .frame))
            XCTFail("a frame came out of a session that decodes none")
        } catch {
            XCTAssertEqual(error as? PictureError, .failed("this session does not decode frames"))
        }
    }

    func testTheFullPhotoStopsTheStreamAndBringsEverythingBack() async throws {
        try await link.start()
        let hearing = GlassesSpeechSource(link: link)
        let heard = Log(try await hearing.start(vocabulary: []))
        await status("the taps and the button are on") { $0.inputsActive }
        _ = try await picture(PictureRequest(way: .frame))
        let framesBefore = link.camera.facts.frames

        let began = ContinuousClock.now
        let jpeg = try await pictures.latestPicture(PictureRequest(way: .frame, fullPhoto: true, maxSide: 1280))
        report("photo: \(jpeg.count) bytes after \(ContinuousClock.now - began)")

        let seen = try XCTUnwrap(PictureCheck(jpeg))
        // The test photo is 4032 x 3024.
        XCTAssertEqual(seen.width, 1280)
        XCTAssertEqual(seen.height, 960)
        XCTAssertTrue(seen.showsTheBench)
        XCTAssertEqual(seen.kind, .photo, "this is not the photo the glasses were given")
        let text = try await seen.readText()
        XCTAssertTrue(text.contains("STEP 5"), "the text in the picture reads \(text)")

        // Afterwards: the stream runs, frames arrive, the wearer is heard, the taps work.
        let now = await status("the stream is back") { $0.session == .running && $0.stream == .streaming }
        XCTAssertNil(now.problem)
        let fresh = try await picture(PictureRequest(way: .frame))
        XCTAssertEqual(PictureCheck(fresh)?.kind, .feed)
        XCTAssertNotEqual(link.camera.facts.frames, framesBefore)
        await glassesListen()
        glasses.say("okay spotter look", final: true)
        let stillHeard = await heard.wait { $0.contains { $0.text == "okay spotter look" } }
        XCTAssertTrue(stillHeard, "nothing was heard after the photo")
        await status("the taps and the button are back") { $0.inputsActive }
        glasses.doubleTap()
        let tapped = await events.waitFor(.doubleTap)
        XCTAssertTrue(tapped)
        // The loop is told nothing: for it the session never stopped.
        await events.expect([.sessionStarted, .doubleTap])
        heard.stop()
        await hearing.stop()
    }

    func testAFailedPhotoIsACleanErrorAndTheStreamComesBack() async throws {
        try await link.start()
        _ = try await picture(PictureRequest(way: .frame))
        glasses.failNextPhoto()
        do {
            let data = try await pictures.latestPicture(PictureRequest(fullPhoto: true))
            XCTFail("a photo of \(data.count) bytes came although the glasses failed to take one")
        } catch let error as PictureError {
            report("failed photo: \(error)")
            if case .failed = error {} else { XCTFail("expected .failed, got \(error)") }
        }
        await status("the stream is back") { $0.session == .running && $0.stream == .streaming }
        let fresh = try await picture(PictureRequest(way: .frame))
        XCTAssertEqual(PictureCheck(fresh)?.kind, .feed)
    }

    func testAPictureOlderThanTheLimitIsRefused() async throws {
        try await link.start()
        _ = try await picture(PictureRequest(way: .frame))

        // The wearer taps the temple: the stream stands still. The last frame gets older and older.
        glasses.tapTemple()
        await status("paused") { $0.session == .paused }
        try await Task.sleep(for: .milliseconds(Int(config.maxFrameAgeSeconds * 1000) + 500))
        do {
            let data = try await pictures.latestPicture(PictureRequest(way: .frame))
            XCTFail("an old frame of \(data.count) bytes was handed out as new")
        } catch let error as PictureError {
            guard case .stale(let seconds) = error else { return XCTFail("expected .stale, got \(error)") }
            report("stale: refused a frame \(seconds) seconds old; the limit is \(config.maxFrameAgeSeconds)")
            XCTAssertGreaterThan(seconds, config.maxFrameAgeSeconds)
        }
        // A still cannot be had from a stream that stands still either.
        do {
            _ = try await pictures.latestPicture(PictureRequest(way: .still))
            XCTFail("a still came from a paused stream")
        } catch {
            XCTAssertEqual(error as? PictureError, .cameraOff)
        }

        glasses.tapTemple()
        await status("running again") { $0.session == .running }
        let fresh = try await picture(PictureRequest(way: .frame))
        XCTAssertEqual(PictureCheck(fresh)?.kind, .feed)
    }

    func testThereIsNoPictureWithoutASession() async throws {
        for request in [PictureRequest(way: .frame), PictureRequest(way: .still), PictureRequest(fullPhoto: true)] {
            do {
                _ = try await pictures.latestPicture(request)
                XCTFail("a picture came with no session: \(request)")
            } catch {
                XCTAssertEqual(error as? PictureError, .cameraOff, "\(request)")
            }
        }
    }

    func testAStillThatWasGivenUpOnIsNotHandedToTheNextAsker() async throws {
        try await link.start()
        let pictures = self.pictures
        // The loop stops waiting for a picture after a few seconds, and cancels the asking.
        for _ in 0..<5 {
            let asking = Task { try await pictures.latestPicture(PictureRequest(way: .still)) }
            // Sometimes at once, sometimes a moment later, when the glasses have been asked already.
            if Bool.random() { try await Task.sleep(for: .milliseconds(5)) }
            asking.cancel()
            _ = await asking.result
        }
        // Whatever arrived late was dropped. The next asker gets a still of their own, and promptly.
        let began = ContinuousClock.now
        let jpeg = try await pictures.latestPicture(PictureRequest(way: .still))
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(3))
        XCTAssertEqual(PictureCheck(jpeg)?.kind, .still)
        let again = try await pictures.latestPicture(PictureRequest(way: .still))
        XCTAssertEqual(PictureCheck(again)?.kind, .still)
    }

    func testAnAskerWhoGivesUpOnAPhotoGetsAnAnswerAtOnceAndTheStreamStillComesBack() async throws {
        try await link.start()
        _ = try await picture(PictureRequest(way: .frame))
        let pictures = self.pictures
        let asking = Task { try await pictures.latestPicture(PictureRequest(fullPhoto: true)) }
        asking.cancel()
        let began = ContinuousClock.now
        let result = await asking.result
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(1))
        if case .success = result {
            // The simulated glasses can be quicker than the cancelling. That is fine too.
        } else if case .failure(let error) = result {
            XCTAssertEqual(error as? PictureError, .timedOut)
        }
        await status("the stream is back") { $0.session == .running && $0.stream == .streaming }
        let fresh = try await picture(PictureRequest(way: .frame))
        XCTAssertEqual(PictureCheck(fresh)?.kind, .feed)
    }
}

/// The picture tools by themselves. No glasses.
final class PictureToolsTests: XCTestCase {

    func testFittedKeepsTheShape() {
        XCTAssertTrue(PictureTools.fitted(width: 4032, height: 3024, maxSide: 1280) == (1280, 960))
        XCTAssertTrue(PictureTools.fitted(width: 720, height: 1280, maxSide: 1280) == (720, 1280))
        XCTAssertTrue(PictureTools.fitted(width: 720, height: 1280, maxSide: 640) == (360, 640))
        XCTAssertTrue(PictureTools.fitted(width: 10, height: 5000, maxSide: 100) == (1, 100))
    }

    @MainActor
    func testAPictureThatIsNotAJPEGIsMadeIntoOne() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        let png = renderer.pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        XCTAssertFalse(PictureTools.looksLikeJPEG(png))
        let jpeg = try XCTUnwrap(PictureTools.jpeg(from: png, maxSide: 150, quality: 0.8))
        XCTAssertTrue(PictureTools.looksLikeJPEG(jpeg))
        XCTAssertTrue(try XCTUnwrap(PictureTools.size(of: jpeg)) == (150, 100))
        // Small enough, but not a JPEG: still made into one, at its own size.
        let same = try XCTUnwrap(PictureTools.jpeg(from: png, maxSide: 1280, quality: 0.8))
        XCTAssertTrue(PictureTools.looksLikeJPEG(same))
        XCTAssertTrue(try XCTUnwrap(PictureTools.size(of: same)) == (300, 200))
    }

    /// A JPEG as glasses might write it: stored sideways, with a place, a time, a maker and a serial number
    /// in it. Every value is made up.
    private func taggedJPEG(width: Int, height: Int) throws -> Data {
        let colours = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colours,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.9, green: 0.9, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height / 4))
        let image = try XCTUnwrap(context.makeImage())
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        let tags: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 12.3456, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 65.4321, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "MadeUpMaker", kCGImagePropertyTIFFModel: "MadeUpModel",
                kCGImagePropertyTIFFDateTime: "2026:01:02 03:04:05",
            ] as [CFString: Any],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05", kCGImagePropertyExifBodySerialNumber: "SERIAL-0001",
            ] as [CFString: Any],
        ]
        CGImageDestinationAddImage(destination, image, tags as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func tags(of file: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(file as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testNothingTheGlassesWroteIntoAPictureFileGoesWithThePicture() throws {
        // Small enough already (1280 on its long side), so nothing has to be made smaller.
        let file = try taggedJPEG(width: 1280, height: 720)
        let before = try tags(of: file)
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the test picture has no place in it")
        XCTAssertEqual((before[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String, "MadeUpModel")
        XCTAssertEqual(before[kCGImagePropertyOrientation] as? Int, 6)

        let sent = try XCTUnwrap(PictureTools.jpeg(from: file, maxSide: 1280, quality: 0.8))
        XCTAssertTrue(PictureTools.looksLikeJPEG(sent))
        let after = try tags(of: sent)
        XCTAssertNil(after[kCGImagePropertyGPSDictionary], "the place the picture was taken at went with it")
        let tiff = after[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertNil(tiff?[kCGImagePropertyTIFFMake])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFModel])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFDateTime])
        let exif = after[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal], "the time the picture was taken at went with it")
        XCTAssertNil(exif?[kCGImagePropertyExifBodySerialNumber])
        XCTAssertNotNil(file.range(of: Data("MadeUpModel".utf8)), "the test picture does not carry its tags as plain text")
        XCTAssertNil(sent.range(of: Data("MadeUp".utf8)), "a made-up tag is still somewhere in the file")
        XCTAssertNil(sent.range(of: Data("SERIAL-0001".utf8)))
        // Stored sideways, sent upright: nobody has to read a tag to know which way is up.
        XCTAssertTrue([nil, 1].contains(after[kCGImagePropertyOrientation] as? Int), "\(String(describing: after[kCGImagePropertyOrientation]))")
        XCTAssertTrue(try XCTUnwrap(PictureTools.size(of: sent)) == (720, 1280))

        // The same for a larger one, which was always made again.
        let large = try XCTUnwrap(PictureTools.jpeg(from: try taggedJPEG(width: 1600, height: 900), maxSide: 1280, quality: 0.8))
        XCTAssertNil(try tags(of: large)[kCGImagePropertyGPSDictionary])
        XCTAssertTrue(try XCTUnwrap(PictureTools.size(of: large)) == (720, 1280))
    }

    func testWhatIsNotAPictureGivesNothing() {
        XCTAssertNil(PictureTools.jpeg(from: Data("not a picture".utf8), maxSide: 1280, quality: 0.8))
        XCTAssertNil(PictureTools.size(of: Data()))
    }
}
