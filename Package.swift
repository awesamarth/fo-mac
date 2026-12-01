// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FoMac",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "FoMac", targets: ["FoMac"])],
    dependencies: [
        // In-app voice conversations (Android uses LiveKit rooms issued by Wajo).
        .package(url: "https://github.com/livekit/client-sdk-swift.git", exact: "2.20.1"),
    ],
    targets: [
        .target(name: "FoCore", path: "src/FoCore"),
        .executableTarget(
            name: "FoMac",
            dependencies: ["FoCore", .product(name: "LiveKit", package: "client-sdk-swift")],
            path: "src/FoMac",
            // LiveKit's WebRTC ships as a dynamic framework embedded in Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
