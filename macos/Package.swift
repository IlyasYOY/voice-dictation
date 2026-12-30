// swift-tools-version: 6.2
import PackageDescription
import Foundation

let fluidAudio: Package.Dependency =
    ProcessInfo.processInfo.environment["VOICE_LOCAL_FLUIDAUDIO"].map { .package(path: $0) }
    ?? .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.3", traits: [])

let package = Package(
    name: "VoiceDictation",
    platforms: [.macOS(.v14)],
    dependencies: [fluidAudio, .package(path: "../android/native")],
    targets: [
        .executableTarget(name: "VoiceDictation", dependencies: [
            .product(name: "FluidAudio", package: "FluidAudio"), .product(name: "CTiny", package: "native")
        ])
    ],
    swiftLanguageModes: [.v5]
)
