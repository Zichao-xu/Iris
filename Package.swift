// swift-tools-version: 6.2

import PackageDescription
import Foundation

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vlcRoot = packageRoot + "/Dependencies/VLC"

let assRoot = packageRoot + "/Dependencies/ASS"

let package = Package(
    name: "BDMenuPlayer",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "BDMenuPlayer", targets: ["BDMenuPlayer"])
    ],
    targets: [
        .target(
            name: "CBlurayBridge",
            path: "Sources/CBlurayBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I/opt/homebrew/opt/libbluray/include"])
            ],
            linkerSettings: [
                .unsafeFlags(["-L/opt/homebrew/opt/libbluray/lib"]),
                .linkedLibrary("bluray")
            ]
        ),
        .target(
            name: "CVLCBridge",
            path: "Sources/CVLCBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(vlcRoot)/include"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(vlcRoot)/lib",
                    "-Xlinker", "-rpath",
                    "-Xlinker", "@executable_path/../Resources/VLC/lib",
                    "-Xlinker", "-rpath",
                    "-Xlinker", "\(vlcRoot)/lib"
                ]),
                .linkedLibrary("vlc")
            ]
        ),
        .target(
            name: "CASSBridge",
            path: "Sources/CASSBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-I\(assRoot)/include"])],
            linkerSettings: [.unsafeFlags(["-L\(assRoot)/lib", "-Xlinker", "-rpath", "-Xlinker", "\(assRoot)/lib", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]), .linkedLibrary("ass")]
        ),
        .executableTarget(
            name: "BDMenuPlayer",
            dependencies: ["CBlurayBridge", "CVLCBridge", "CASSBridge"],
            path: "Sources/BDMenuPlayer"
        ),
        .testTarget(
            name: "BDMenuPlayerTests",
            dependencies: ["BDMenuPlayer", "CBlurayBridge", "CVLCBridge", "CASSBridge"],
            path: "Tests/BDMenuPlayerTests"
        )
    ]
)
