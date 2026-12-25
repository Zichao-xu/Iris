// swift-tools-version: 6.0
import PackageDescription

// Everything a player needs except its interface, so it can move into another app whole.
//   CIrisDisc  C, portable: libbluray navigation, menu graphics, one continuous stream
//   IrisCore   disc sources, the playback engine protocol, the player model
//   IrisMPV    the engine used today
let package = Package(
    name: "IrisKit",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "IrisCore", targets: ["IrisCore"]),
        .library(name: "IrisMPV", targets: ["IrisMPV"])
    ],
    dependencies: [
        .package(url: "https://github.com/mpvkit/MPVKit.git", exact: "1.1.1")
    ],
    targets: [
        .target(name: "CIrisDisc", dependencies: [.product(name: "MPVKit", package: "MPVKit")], linkerSettings: [.linkedFramework("JavaScriptCore")]),
        .target(name: "IrisCore", dependencies: ["CIrisDisc"], resources: [.copy("BDJ"), .copy("DualASS.js")]),
        .target(name: "IrisMPV", dependencies: ["IrisCore", .product(name: "MPVKit", package: "MPVKit")]),
        .executableTarget(name: "irisprobe", dependencies: ["IrisCore", "IrisMPV"]),
        .testTarget(name: "IrisCoreTests", dependencies: ["IrisCore", "IrisMPV"])
    ],
    swiftLanguageModes: [.v5]
)
