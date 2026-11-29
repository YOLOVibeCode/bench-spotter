// swift-tools-version: 6.0
import PackageDescription

// The app's logic, with no hardware in it. It builds for the iPhone and for the Mac,
// and `swift test` runs every test on the Mac in a few seconds.
let package = Package(
    name: "SpotterCore",
    platforms: [.iOS("26.0"), .macOS("15.0")],
    products: [
        .library(name: "SpotterCore", targets: ["SpotterCore"]),
        // Fakes for every interface in SpotterCore. The app's own tests use them too.
        .library(name: "SpotterCoreTesting", targets: ["SpotterCoreTesting"]),
    ],
    targets: [
        .target(name: "SpotterCore"),
        .target(name: "SpotterCoreTesting", dependencies: ["SpotterCore"]),
        .testTarget(name: "SpotterCoreTests", dependencies: ["SpotterCore", "SpotterCoreTesting"]),
    ],
    swiftLanguageModes: [.v6]
)
