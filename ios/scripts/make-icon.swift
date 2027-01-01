#!/usr/bin/env swift
// Makes the app's icon, its colours and the mark on the launch screen. Run on a Mac:
//
//     swift ios/scripts/make-icon.swift ios/BenchSpotter/Assets.xcassets
//     swift ios/scripts/make-icon.swift ios/BenchSpotter/Assets.xcassets --preview /some/folder/icon-preview.png
//
// Everything is drawn here from nothing: a pair of glasses and a spark, the spotter that notices. It writes
//
//     AppIcon.appiconset      1024 x 1024: the icon, its dark version and its tinted version
//     AccentColor.colorset    the app's colour: buttons, links, switches
//     LaunchBackground.colorset, LaunchMark.imageset    the launch screen: the mark on the screens' own grey
//
// --preview also draws the icon as the Home Screen shows it, light and dark, at three sizes, to look at.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: Colours

struct RGB {
    let r: CGFloat, g: CGFloat, b: CGFloat
    init(_ hex: UInt32) {
        r = CGFloat((hex >> 16) & 0xFF) / 255
        g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255
    }
    func cg(_ alpha: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
    var json: [String: String] {
        ["red": String(format: "0x%02X", Int(r * 255)), "green": String(format: "0x%02X", Int(g * 255)),
         "blue": String(format: "0x%02X", Int(b * 255)), "alpha": "1.000"]
    }
}

/// The app's colour. White text on it reads at 5:1, and the dark version at 3:1 for large bold text.
let accentLight = RGB(0x0B7A83)
let accentDark = RGB(0x1AA3AD)
let gradientTop = RGB(0x17A5AF)
let gradientBottom = RGB(0x0A5C64)
let spark = RGB(0xFFB21E)
let glassesOnDark = RGB(0x6FD6DD)
let markColour = RGB(0x139AA4)
/// The grey behind the screens' lists, so the launch screen turns into the first screen without a flash.
let groupedLight = RGB(0xF2F2F7)
let groupedDark = RGB(0x000000)

// MARK: Drawing

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func context(size: Int, opaque: Bool) -> CGContext {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: info)!
    // Drawn with the origin at the top left, in a box 1024 wide, whatever the real size.
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    return ctx
}

/// One lens: flat on top, fuller below.
func lens(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let top: CGFloat = 46, bottom: CGFloat = 112
    path.move(to: CGPoint(x: x + top, y: y))
    path.addLine(to: CGPoint(x: x + width - top, y: y))
    path.addQuadCurve(to: CGPoint(x: x + width, y: y + top), control: CGPoint(x: x + width, y: y))
    path.addLine(to: CGPoint(x: x + width - 8, y: y + height - bottom))
    path.addQuadCurve(to: CGPoint(x: x + width - bottom - 8, y: y + height), control: CGPoint(x: x + width - 8, y: y + height))
    path.addLine(to: CGPoint(x: x + bottom + 8, y: y + height))
    path.addQuadCurve(to: CGPoint(x: x + 8, y: y + height - bottom), control: CGPoint(x: x + 8, y: y + height))
    path.addLine(to: CGPoint(x: x, y: y + top))
    path.addQuadCurve(to: CGPoint(x: x + top, y: y), control: CGPoint(x: x, y: y))
    path.closeSubpath()
    return path
}

/// A four-pointed spark.
func sparkPath(centre: CGPoint, outer: CGFloat, inner: CGFloat) -> CGPath {
    let path = CGMutablePath()
    for point in 0..<8 {
        let angle = CGFloat(point) * .pi / 4 - .pi / 2
        let radius = point.isMultiple(of: 2) ? outer : inner
        let p = CGPoint(x: centre.x + cos(angle) * radius, y: centre.y + sin(angle) * radius)
        if point == 0 { path.move(to: p) } else { path.addLine(to: p) }
    }
    path.closeSubpath()
    return path
}

/// The glasses and the spark. `glass` fills the lenses faintly; nil leaves them open.
func drawMark(_ ctx: CGContext, frame: CGColor, glass: CGColor?, sparkColour: CGColor) {
    let left = lens(x: 148, y: 452, width: 316, height: 236)
    let right = lens(x: 560, y: 452, width: 316, height: 236)
    if let glass {
        ctx.setFillColor(glass)
        ctx.addPath(left)
        ctx.addPath(right)
        ctx.fillPath()
    }
    ctx.setStrokeColor(frame)
    ctx.setLineWidth(50)
    ctx.addPath(left)
    ctx.addPath(right)
    // The bridge, and the brow of each lens carried out to the hinges.
    ctx.move(to: CGPoint(x: 464, y: 500))
    ctx.addQuadCurve(to: CGPoint(x: 560, y: 500), control: CGPoint(x: 512, y: 452))
    ctx.move(to: CGPoint(x: 148, y: 470))
    ctx.addLine(to: CGPoint(x: 112, y: 458))
    ctx.move(to: CGPoint(x: 876, y: 470))
    ctx.addLine(to: CGPoint(x: 912, y: 458))
    ctx.strokePath()
    ctx.setFillColor(sparkColour)
    ctx.addPath(sparkPath(centre: CGPoint(x: 760, y: 292), outer: 104, inner: 28))
    ctx.fillPath()
    ctx.addPath(sparkPath(centre: CGPoint(x: 880, y: 196), outer: 44, inner: 13))
    ctx.fillPath()
}

enum Look { case light, dark, tinted }

func icon(_ look: Look, size: Int = 1024) -> CGImage {
    let ctx = context(size: size, opaque: look == .light)
    switch look {
    case .light:
        let gradient = CGGradient(colorsSpace: srgb, colors: [gradientTop.cg(), gradientBottom.cg()] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 1024), options: [])
        drawMark(ctx, frame: CGColor(gray: 1, alpha: 1), glass: CGColor(gray: 1, alpha: 0.13), sparkColour: spark.cg())
    case .dark:
        // No background: the Home Screen puts its own dark one behind.
        drawMark(ctx, frame: glassesOnDark.cg(), glass: glassesOnDark.cg(0.12), sparkColour: spark.cg())
    case .tinted:
        // Grey only: the phone colours it with the owner's tint.
        drawMark(ctx, frame: CGColor(gray: 1, alpha: 1), glass: CGColor(gray: 1, alpha: 0.15), sparkColour: CGColor(gray: 0.78, alpha: 1))
    }
    return ctx.makeImage()!
}

func launchMark(pixels: Int) -> CGImage {
    let ctx = context(size: pixels, opaque: false)
    drawMark(ctx, frame: markColour.cg(), glass: markColour.cg(0.10), sparkColour: spark.cg())
    return ctx.makeImage()!
}

// MARK: Files

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot write \(url.path)"])
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "make-icon", code: 2, userInfo: [NSLocalizedDescriptionKey: "cannot write \(url.path)"])
    }
}

func writeJSON(_ object: Any, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try (data + Data("\n".utf8)).write(to: url)
}

func folder(_ url: URL) throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func colourSet(light: RGB, dark: RGB) -> [String: Any] {
    [
        "colors": [
            ["idiom": "universal", "color": ["color-space": "srgb", "components": light.json]],
            ["idiom": "universal", "appearances": [["appearance": "luminosity", "value": "dark"]],
             "color": ["color-space": "srgb", "components": dark.json]],
        ],
        "info": ["author": "xcode", "version": 1],
    ]
}

func preview(to url: URL) throws {
    let tile = 300, gap = 40
    let width = gap + 3 * (tile + gap), height = 2 * (tile + gap) + gap
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let rows: [(CGColor, CGImage, CGColor?)] = [
        (CGColor(srgbRed: 0.82, green: 0.86, blue: 0.93, alpha: 1), icon(.light), nil),
        (CGColor(srgbRed: 0.07, green: 0.08, blue: 0.10, alpha: 1), icon(.dark), CGColor(srgbRed: 0.13, green: 0.13, blue: 0.15, alpha: 1)),
    ]
    for (row, (ground, image, under)) in rows.enumerated() {
        let y = height - (row + 1) * (tile + gap)
        ctx.setFillColor(ground)
        ctx.fill(CGRect(x: 0, y: y - gap / 2, width: width, height: tile + gap))
        for (column, side) in [tile, tile * 2 / 3, tile / 3].enumerated() {
            let x = gap + column * (tile + gap) + (tile - side) / 2
            let box = CGRect(x: x, y: y + (tile - side) / 2, width: side, height: side)
            let shape = CGPath(roundedRect: box, cornerWidth: CGFloat(side) * 0.225, cornerHeight: CGFloat(side) * 0.225, transform: nil)
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            if let under { ctx.setFillColor(under); ctx.fill(box) }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: box)
            ctx.restoreGState()
        }
    }
    try writePNG(ctx.makeImage()!, to: url)
}

let arguments = CommandLine.arguments.dropFirst()
guard let out = arguments.first else {
    print("usage: swift ios/scripts/make-icon.swift <Assets.xcassets folder> [--preview <file.png>]")
    exit(1)
}
let assets = try folder(URL(fileURLWithPath: out))
try writeJSON(["info": ["author": "xcode", "version": 1]], to: assets.appendingPathComponent("Contents.json"))

let iconFolder = try folder(assets.appendingPathComponent("AppIcon.appiconset"))
try writePNG(icon(.light), to: iconFolder.appendingPathComponent("AppIcon.png"))
try writePNG(icon(.dark), to: iconFolder.appendingPathComponent("AppIcon-dark.png"))
try writePNG(icon(.tinted), to: iconFolder.appendingPathComponent("AppIcon-tinted.png"))
try writeJSON([
    "images": [
        ["filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"],
        ["appearances": [["appearance": "luminosity", "value": "dark"]], "filename": "AppIcon-dark.png",
         "idiom": "universal", "platform": "ios", "size": "1024x1024"],
        ["appearances": [["appearance": "luminosity", "value": "tinted"]], "filename": "AppIcon-tinted.png",
         "idiom": "universal", "platform": "ios", "size": "1024x1024"],
    ],
    "info": ["author": "xcode", "version": 1],
], to: iconFolder.appendingPathComponent("Contents.json"))

try writeJSON(colourSet(light: accentLight, dark: accentDark),
              to: try folder(assets.appendingPathComponent("AccentColor.colorset")).appendingPathComponent("Contents.json"))
try writeJSON(colourSet(light: groupedLight, dark: groupedDark),
              to: try folder(assets.appendingPathComponent("LaunchBackground.colorset")).appendingPathComponent("Contents.json"))

// The mark on the launch screen: 160 points wide.
let markFolder = try folder(assets.appendingPathComponent("LaunchMark.imageset"))
try writePNG(launchMark(pixels: 320), to: markFolder.appendingPathComponent("LaunchMark@2x.png"))
try writePNG(launchMark(pixels: 480), to: markFolder.appendingPathComponent("LaunchMark@3x.png"))
try writeJSON([
    "images": [
        ["idiom": "universal", "scale": "1x"],
        ["filename": "LaunchMark@2x.png", "idiom": "universal", "scale": "2x"],
        ["filename": "LaunchMark@3x.png", "idiom": "universal", "scale": "3x"],
    ],
    "info": ["author": "xcode", "version": 1],
], to: markFolder.appendingPathComponent("Contents.json"))

if let at = arguments.firstIndex(of: "--preview"), arguments.index(after: at) < arguments.endIndex {
    try preview(to: URL(fileURLWithPath: arguments[arguments.index(after: at)]))
}
print("Wrote the icon, the colours and the launch mark to \(assets.path)")
