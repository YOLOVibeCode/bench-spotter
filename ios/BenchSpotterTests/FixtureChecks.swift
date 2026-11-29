import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Reads a picture back, to tell whether it is one of the test pictures made by
/// `ios/scripts/make-fixtures.swift`. The places and colours here are the ones that script draws.
struct PictureCheck {
    enum Kind: String {
        /// The camera stream's video: says "STEP 3", orange square.
        case feed
        /// The still from the stream: says "STEP 4", magenta square.
        case still
        /// The full photo: says "STEP 5", cyan square.
        case photo

        var text: String {
            switch self {
            case .feed: return "STEP 3"
            case .still: return "STEP 4"
            case .photo: return "STEP 5"
            }
        }
    }

    let width: Int
    let height: Int
    let image: CGImage
    private let pixels: [UInt8]

    /// `nil` when the data is not a picture.
    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let colours = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        width = image.width
        height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: colours, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        self.image = image
        self.pixels = pixels
    }

    var longSide: Int { max(width, height) }

    /// The colour at a place given as parts of the width and height, from the top left. The mean of a small
    /// patch, so that compression does not matter.
    func colour(x: Double, y: Double) -> (red: Int, green: Int, blue: Int) {
        let centreX = min(width - 1, max(0, Int(x * Double(width))))
        let centreY = min(height - 1, max(0, Int(y * Double(height))))
        var sum = (0, 0, 0)
        var count = 0
        for row in max(0, centreY - 2)...min(height - 1, centreY + 2) {
            for column in max(0, centreX - 2)...min(width - 1, centreX + 2) {
                let at = (row * width + column) * 4
                sum.0 += Int(pixels[at])
                sum.1 += Int(pixels[at + 1])
                sum.2 += Int(pixels[at + 2])
                count += 1
            }
        }
        return (sum.0 / count, sum.1 / count, sum.2 / count)
    }

    private func near(_ colour: (red: Int, green: Int, blue: Int), _ red: Int, _ green: Int, _ blue: Int) -> Bool {
        abs(colour.red - red) < 70 && abs(colour.green - green) < 70 && abs(colour.blue - blue) < 70
    }

    /// True when the white card, the three wires and the dark bench are where the script draws them.
    var showsTheBench: Bool {
        near(colour(x: 0.5, y: 0.15), 255, 255, 255)  // the card
            && near(colour(x: 0.5, y: 0.56), 41, 43, 46)  // the bench
            && near(colour(x: 0.5, y: 0.63), 255, 0, 0)  // red wire
            && near(colour(x: 0.5, y: 0.73), 0, 204, 0)  // green wire
            && near(colour(x: 0.5, y: 0.83), 0, 0, 255)  // blue wire
    }

    /// Which of the three test pictures this is, by the colour of its square.
    var kind: Kind? {
        let square = colour(x: 0.12, y: 0.935)
        if near(square, 255, 153, 0) { return .feed }
        if near(square, 255, 0, 255) { return .still }
        if near(square, 0, 255, 255) { return .photo }
        return nil
    }

    /// The lines of text a text recogniser finds in the picture.
    func readText() async throws -> [String] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        return try await request.perform(on: image).compactMap { $0.topCandidates(1).first?.string }
    }
}
