#!/usr/bin/env swift
// Makes the test pictures for the simulated glasses. Run on a Mac:
//
//     swift ios/scripts/make-fixtures.swift ios/Fixtures
//
// It writes three files, all drawn here from nothing:
//
//     bench-feed.mov    a 2 second HEVC video, 720 x 1280: what the simulated camera stream shows
//     bench-still.jpg   1600 x 1200: what a still from the running stream gives
//     bench-photo.jpg   4032 x 3024: what the full photo gives
//
// Each one shows a white card with large text ("STEP 3", "STEP 4", "STEP 5"), three wires (red, green, blue)
// and a small square whose colour says which file it is. A test can read the text and the colours back from
// the picture that reaches the brain, and so tell that it is the picture the glasses showed.
//
// Where things are, as parts of the width and height (0,0 is the top left corner). The tests use the same
// numbers: ios/BenchSpotterTests/FixtureChecks.swift.
//
//     card     x 0.10 to 0.90, y 0.12 to 0.52, white
//     wires    y 0.60 to 0.66 red, 0.70 to 0.76 green, 0.80 to 0.86 blue, across the whole width
//     square   x 0.04 to 0.20, y 0.89 to 0.98: orange for the feed, magenta for the still, cyan for the photo

import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Fixture {
    let name: String
    let text: String
    let label: String
    let width: Int
    let height: Int
    let square: (CGFloat, CGFloat, CGFloat)
}

let feed = Fixture(name: "bench-feed.mov", text: "STEP 3", label: "FEED", width: 720, height: 1280, square: (1.0, 0.6, 0.0))
let still = Fixture(name: "bench-still.jpg", text: "STEP 4", label: "STILL", width: 1600, height: 1200, square: (1.0, 0.0, 1.0))
let photo = Fixture(name: "bench-photo.jpg", text: "STEP 5", label: "PHOTO", width: 4032, height: 3024, square: (0.0, 1.0, 1.0))

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Draws the bench picture. `context` has its origin at the bottom left, as Core Graphics does.
func draw(_ fixture: Fixture, in context: CGContext) {
    let width = CGFloat(fixture.width)
    let height = CGFloat(fixture.height)
    // A rectangle given as parts of the picture, measured from the top left.
    func box(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) -> CGRect {
        CGRect(x: x0 * width, y: (1 - y1) * height, width: (x1 - x0) * width, height: (y1 - y0) * height)
    }
    func fill(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ rect: CGRect) {
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(rect)
    }
    fill(0.16, 0.17, 0.18, box(0, 0, 1, 1))      // the bench
    fill(1, 1, 1, box(0.10, 0.12, 0.90, 0.52))   // the card
    fill(1, 0, 0, box(0, 0.60, 1, 0.66))         // red wire
    fill(0, 0.8, 0, box(0, 0.70, 1, 0.76))       // green wire
    fill(0, 0, 1, box(0, 0.80, 1, 0.86))         // blue wire
    fill(fixture.square.0, fixture.square.1, fixture.square.2, box(0.04, 0.89, 0.20, 0.98))

    func write(_ text: String, size: CGFloat, centreY: CGFloat) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(
            x: (width - bounds.width) / 2 - bounds.minX,
            y: (1 - centreY) * height - bounds.height / 2 - bounds.minY)
        CTLineDraw(line, context)
    }
    // The card is 0.8 of the width. The large text fills most of it.
    write(fixture.text, size: width * 0.19, centreY: 0.27)
    write(fixture.label, size: width * 0.08, centreY: 0.43)
}

func makeImage(_ fixture: Fixture) -> CGImage {
    guard
        let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
            data: nil, width: fixture.width, height: fixture.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { fail("could not make a drawing context") }
    draw(fixture, in: context)
    guard let image = context.makeImage() else { fail("could not make the picture") }
    return image
}

func writeJPEG(_ fixture: Fixture, to folder: URL, quality: Double) {
    let url = folder.appendingPathComponent(fixture.name)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { fail("could not create \(url.path)") }
    let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(destination, makeImage(fixture), options)
    guard CGImageDestinationFinalize(destination) else { fail("could not write \(url.path)") }
}

func writeVideo(_ fixture: Fixture, to folder: URL, seconds: Int, framesPerSecond: Int32) {
    let url = folder.appendingPathComponent(fixture.name)
    try? FileManager.default.removeItem(at: url)
    let image = makeImage(fixture)
    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { fail("could not create \(url.path)") }
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.hevc,
        AVVideoWidthKey: fixture.width,
        AVVideoHeightKey: fixture.height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 600_000,
            AVVideoMaxKeyFrameIntervalKey: Int(framesPerSecond),
            AVVideoAllowFrameReorderingKey: false,
        ] as [String: Any],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: fixture.width,
            kCVPixelBufferHeightKey as String: fixture.height,
        ])
    writer.add(input)
    guard writer.startWriting() else { fail("the video writer did not start: \(String(describing: writer.error))") }
    writer.startSession(atSourceTime: .zero)

    guard let pool = adaptor.pixelBufferPool else { fail("the video writer gave no pixel buffers") }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { fail("no colour space") }
    for frame in 0..<(seconds * Int(framesPerSecond)) {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { fail("no pixel buffer for frame \(frame)") }
        CVPixelBufferLockBaseAddress(buffer, [])
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: fixture.width, height: fixture.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { fail("could not draw frame \(frame)") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: fixture.width, height: fixture.height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        while !input.isReadyForMoreMediaData { usleep(2_000) }
        let time = CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            fail("frame \(frame) was refused: \(String(describing: writer.error))")
        }
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed else { fail("the video was not written: \(String(describing: writer.error))") }
}

guard CommandLine.arguments.count == 2 else {
    fail("usage: swift make-fixtures.swift <folder to write into>")
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
} catch {
    fail("could not create \(folder.path): \(error)")
}

writeVideo(feed, to: folder, seconds: 2, framesPerSecond: 24)
writeJPEG(still, to: folder, quality: 0.8)
writeJPEG(photo, to: folder, quality: 0.6)

var total = 0
for fixture in [feed, still, photo] {
    let path = folder.appendingPathComponent(fixture.name).path
    let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? 0
    total += size
    print("\(fixture.name)  \(fixture.width) x \(fixture.height)  \(size) bytes")
}
print("total \(total) bytes")
