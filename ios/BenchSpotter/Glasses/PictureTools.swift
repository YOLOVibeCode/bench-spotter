import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes the JPEG that goes to the brain: never larger than asked on its long side.
enum PictureTools {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// A decoded frame as JPEG data, made smaller when its long side is over `maxSide`.
    static func jpeg(from pixels: DecodedPixels, maxSide: Int, quality: Double) -> Data? {
        guard let colours = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var image = CIImage(cvPixelBuffer: pixels.buffer)
        let longSide = max(pixels.width, pixels.height)
        if maxSide > 0, longSide > maxSide {
            let scale = Double(maxSide) / Double(longSide)
            image = image.applyingFilter(
                "CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
            // The filter can leave a part of a pixel at the edge.
            let size = fitted(width: pixels.width, height: pixels.height, maxSide: maxSide)
            image = image.cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: image, colorSpace: colours, options: [key: quality])
    }

    /// A picture file from the glasses (JPEG or HEIC) as JPEG data no larger than `maxSide`.
    ///
    /// The picture is always made again from its pixels, also when it is a JPEG that is small enough
    /// already. So nothing the glasses wrote into the file beside the picture goes to the brain: no place,
    /// no time, no name of a device. A picture that was stored sideways comes out upright.
    static func jpeg(from file: Data, maxSide: Int, quality: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil), let size = size(of: source) else {
            return nil
        }
        let longSide = max(size.width, size.height)

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide > 0 ? min(maxSide, longSide) : longSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// The width and height of a picture file, in pixels, without decoding it. `nil` when it is not a picture.
    static func size(of file: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil) else { return nil }
        return size(of: source)
    }

    /// True when the data starts and ends the way a JPEG file does.
    static func looksLikeJPEG(_ data: Data) -> Bool {
        data.count > 4 && data.prefix(2) == Data([0xFF, 0xD8]) && data.suffix(2) == Data([0xFF, 0xD9])
    }

    /// The size a picture gets when its long side is brought down to `maxSide`.
    static func fitted(width: Int, height: Int, maxSide: Int) -> (width: Int, height: Int) {
        let longSide = max(width, height)
        guard maxSide > 0, longSide > maxSide else { return (width, height) }
        let scale = Double(maxSide) / Double(longSide)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    private static func size(of source: CGImageSource) -> (width: Int, height: Int)? {
        guard
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // A picture taken sideways says so; turned upright, its sides swap.
        let turned = (properties[kCGImagePropertyOrientation] as? Int).map { $0 >= 5 } ?? false
        return turned ? (height, width) : (width, height)
    }
}
