// swift-tools-version: 6.2
import PackageDescription
import Foundation

let tiny = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../macos/.build/tiny").standardizedFileURL.path
let package = Package(
    name: "VoiceSpeech",
    products: [.library(name: "CTiny", targets: ["CTiny"])],
    targets: [
        .target(name: "CTiny", cSettings: [.unsafeFlags(["-I", tiny])],
                linkerSettings: [.linkedLibrary("z"), .unsafeFlags(["-L", tiny, "-ltinyasr"])])
    ]
)
