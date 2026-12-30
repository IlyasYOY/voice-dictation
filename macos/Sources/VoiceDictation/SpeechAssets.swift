import Foundation
import CryptoKit
import CTiny
import FluidAudio

enum SpeechPackage: String, CaseIterable {
    case parakeet, tiny, vocabulary

    var name: String {
        switch self {
        case .parakeet: return "Parakeet Ultra"
        case .tiny: return "Telegram TinyASR"
        case .vocabulary: return "Parakeet CTC 110M"
        }
    }

    var source: String {
        switch self {
        case .parakeet: return "FluidInference/parakeet-ultra-coreml/resolve/95eaa59a39d4394f047a4dc5cce480388a60d1b6"
        case .tiny: return "TelegramMessenger/TinyASR/resolve/0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239/models"
        case .vocabulary: return "FluidInference/parakeet-ctc-110m-coreml/resolve/accdafd8cf8a2ff1cabe3c11e54416b405d409aa"
        }
    }

    struct Asset {
        let path: String
        let bytes: Int
        let hash: String
        let compressed: Int?
        let compressedHash: String?
        init(_ path: String, _ bytes: Int, _ hash: String, _ compressed: Int? = nil, _ compressedHash: String? = nil) {
            precondition(Self.safe(path))
            self.path = path
            self.bytes = bytes
            self.hash = hash
            self.compressed = compressed
            self.compressedHash = compressedHash
        }
        static func safe(_ path: String) -> Bool {
            path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && !$0.hasPrefix(".") && $0.allSatisfy { $0.isLetter || $0.isNumber || "._-".contains($0) }
            }
        }
    }

    var assets: [Asset] {
        switch self {
        case .tiny: return Self.tinyFiles
        case .parakeet: return Self.ultraFiles
        case .vocabulary: return Self.ctcFiles
        }
    }
    var downloadBytes: Int { assets.reduce(0) { $0 + ($1.compressed ?? $1.bytes) } }

    private static let tinyFiles = [
        Asset("en-ru-uk.tzf", 38257705, "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69",
              33400935, "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
        Asset("tinylid.bin", 4443098, "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc",
              3877996, "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"),
        Asset("silero_vad.onnx", 2204103, "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
              1936861, "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
    ]
    private static let ultraFiles = [
        Asset("Decoder.mlmodelc/analytics/coremldata.bin", 243, "fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5"),
        Asset("Decoder.mlmodelc/coremldata.bin", 560, "3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497"),
        Asset("Decoder.mlmodelc/model.mil", 13110, "956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955"),
        Asset("Decoder.mlmodelc/weights/weight.bin", 23604992, "02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4"),
        Asset("Encoder.mlmodelc/analytics/coremldata.bin", 243, "d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d"),
        Asset("Encoder.mlmodelc/coremldata.bin", 514, "397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe"),
        Asset("Encoder.mlmodelc/model.mil", 1002653, "f5d601568a4171d99a314c0fe3f6bc67715da2623732a3fb566e050ea83e5848"),
        Asset("Encoder.mlmodelc/weights/weight.bin", 594211328, "315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b"),
        Asset("JointDecisionv3.mlmodelc/analytics/coremldata.bin", 243, "68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4"),
        Asset("JointDecisionv3.mlmodelc/coremldata.bin", 592, "5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4"),
        Asset("JointDecisionv3.mlmodelc/model.mil", 11777, "791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0"),
        Asset("JointDecisionv3.mlmodelc/weights/weight.bin", 12642764, "3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25"),
        Asset("Preprocessor.mlmodelc/analytics/coremldata.bin", 243, "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        Asset("Preprocessor.mlmodelc/coremldata.bin", 486, "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        Asset("Preprocessor.mlmodelc/metadata.json", 2841, "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf"),
        Asset("Preprocessor.mlmodelc/model.mil", 28181, "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93"),
        Asset("Preprocessor.mlmodelc/weights/weight.bin", 491072, "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        Asset("parakeet_vocab.json", 151122, "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735"),
    ]
    private static let ctcFiles = [
        Asset("AudioEncoder.mlmodelc/analytics/coremldata.bin", 243, "8906c823e9bb3bf6b16d9f0308f98cd70573526333ad85dd767dc3f9ae6b25fa"),
        Asset("AudioEncoder.mlmodelc/coremldata.bin", 505, "a88b002b58193b4c31211754cdfdf220a85f9651dc61caf336ab84400cbc191a"),
        Asset("AudioEncoder.mlmodelc/metadata.json", 3456, "4f288bfe5cbe867ef1e592cdae33578b2fe59ada69182fc12209879558f985c2"),
        Asset("AudioEncoder.mlmodelc/model.mil", 1060924, "2f84ef93a69115e55f3b5d8ce695b3c937de1833d4d229620634fae967cd587e"),
        Asset("AudioEncoder.mlmodelc/weights/weight.bin", 100778304, "af0734b4a5d7465ad9e8bb170f0c53c5e6b91ebb75a9bdf88d3f59ae4ad6aebd"),
        Asset("CtcHead.mlmodelc/analytics/coremldata.bin", 243, "2bb2d397129247a478fce10652d3011e155cf0247e93086bcdc384a754f005d5"),
        Asset("CtcHead.mlmodelc/coremldata.bin", 488, "14df3ea46b298ac3efd8141b7dcab77acdaf2d0c700827bc1435093744ae206d"),
        Asset("CtcHead.mlmodelc/metadata.json", 1865, "d46a845e8b7871f84848201d4ee5808e85e9104da43188fa51c8c416ac8323f4"),
        Asset("CtcHead.mlmodelc/model.mil", 3605, "077c343f7018aee3820ff92a4bd384aeac00b64ab9716d25276e7bfe0dfa2866"),
        Asset("CtcHead.mlmodelc/weights/weight.bin", 1051842, "fb9bead064427ffcb7529c0e3f378e421b4dde8e6d81447b6d1ca3352ca850e1"),
        Asset("MelSpectrogram.mlmodelc/analytics/coremldata.bin", 243, "22f2a8cba1de25c984050566b534a1d8caf22a82f9fe6c1c6f3149a0dd7e8ae3"),
        Asset("MelSpectrogram.mlmodelc/coremldata.bin", 330, "3a32ec67c76aa0aa2faef518413c311493e89aeb7fa11289fa4b8653ab8a160c"),
        Asset("MelSpectrogram.mlmodelc/metadata.json", 1962, "5e11d21a65c02bcfc37db43e941978e5d60d59e0efeadfda08e41f33b4f835d3"),
        Asset("MelSpectrogram.mlmodelc/model.mil", 12584, "0a7cb5693b39667295218bac5c7c09053f6bcd4b32699a83d06ac35d14ac6b79"),
        Asset("MelSpectrogram.mlmodelc/weights/weight.bin", 567712, "0a89c055bfde9022029d3cc59a23e949385e063974460d8eaec3a7614c3eaaa8"),
        Asset("tokenizer.json", 360106, "9f7c517c0bf644b1b690ab037bab4d4c53aecd38e047e7154d011013ab9160db"),
        Asset("vocab.json", 16086, "319d386eead79aadc80df9c3ecc8340d1a727efb7c02a8847eb940380dd61e1f"),
    ]
}

private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let limit: Int
    let report: @Sendable (Int) -> Void
    init(limit: Int, report: @escaping @Sendable (Int) -> Void) {
        self.limit = limit
        self.report = report
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit { downloadTask.cancel() }
        else { report(Int(totalBytesWritten)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

struct SpeechStore {
    static let live: SpeechStore = {
        let args = CommandLine.arguments
        if args.count == 6, args[1] == "--exercise-ui", ["asr", "asr-tiny", "asr-parakeet", "migration"].contains(args[5]), let id = UUID(uuidString: args[4]) {
            return SpeechStore(root: URL(fileURLWithPath: args[3]).appendingPathComponent(id.uuidString)
                .appendingPathComponent("Models"), legacy: false)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return SpeechStore(root: base.appendingPathComponent("Voice Dictation/Models"), legacy: true)
    }()
    let root: URL
    let legacy: Bool
    private let fm = FileManager.default
    func managed(_ model: SpeechPackage) -> URL { root.appendingPathComponent(model.rawValue) }
    func location(_ model: SpeechPackage) -> URL? {
        let folder = managed(model)
        if safe(folder), model.assets.allSatisfy({ asset in
            let file = folder.appendingPathComponent(asset.path)
            return safe(file) && size(file) == asset.bytes
        }) { return folder }
        guard legacy else { return nil }
        if model == .parakeet {
            let shared = AsrModels.defaultCacheDirectory(for: .ultra)
            if AsrModels.modelsExist(at: shared, version: .ultra), usableShared(model, at: shared) { return shared }
        } else if model == .vocabulary {
            let shared = CtcModels.defaultCacheDirectory()
            if CtcModels.modelsExist(at: shared), usableShared(model, at: shared) {
                return shared
            }
        }
        return nil
    }
    // Existing FluidAudio packages may have different metadata or revisions.
    // A missing weight file still makes a compiled model directory unusable.
    func usableShared(_ model: SpeechPackage, at folder: URL) -> Bool {
        model.assets.allSatisfy {
            $0.path.contains("/analytics/") || $0.path.hasSuffix("/metadata.json")
                || (size(folder.appendingPathComponent($0.path)) ?? 0) > 0
        }
    }
    func size(_ file: URL) -> Int? {
        guard let attrs = try? fm.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attrs[.size] as? Int
    }
    func bytes(_ model: SpeechPackage, at folder: URL) -> Int {
        model.assets.reduce(0) { $0 + (size(folder.appendingPathComponent($1.path)) ?? 0) }
    }
    // Only fixed children of our private directory can be replaced or removed.
    func safe(_ folder: URL) -> Bool {
        folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path
    }
    // Reject unexpected entries before removing a partial or complete package.
    // Never recurse through symlinks or delete files the manifest doesn't own.
    private func discard(_ folder: URL, for model: SpeechPackage) throws {
        guard safe(folder) else { throw CloudError.invalid }
        guard fm.fileExists(atPath: folder.path) else { return }
        let paths = model.assets.map(\.path)
        func check(_ dir: URL, prefix: String) throws {
            for child in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                let path = prefix + child.lastPathComponent
                let type = try fm.attributesOfItem(atPath: child.path)[.type] as? FileAttributeType
                if type == .typeDirectory, paths.contains(where: { $0.hasPrefix(path + "/") }) {
                    try check(child, prefix: path + "/")
                } else if type != .typeRegular || !paths.contains(path) {
                    throw CloudError.invalid
                }
            }
        }
        try check(folder, prefix: "")
        try fm.removeItem(at: folder)
    }
    func remove(_ model: SpeechPackage) throws {
        let folder = managed(model)
        guard safe(folder), location(model) == folder else { throw CloudError.noModel }
        try discard(folder, for: model)
    }

    static func validate(_ url: URL, count: Int, sha: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var written = 0
        var hash = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            written += data.count
            guard written <= count else { throw CloudError.invalid }
            hash.update(data: data)
        }
        guard written == count, hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha else {
            throw CloudError.invalid
        }
    }

    func install(_ model: SpeechPackage, progress: @escaping @Sendable (Int) -> Void) async throws {
        guard location(model) == nil else { return }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = root.appendingPathComponent(model.rawValue + ".partial")
        let target = managed(model)
        guard safe(stage), safe(target) else { throw CloudError.invalid }
        try discard(stage, for: model)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? discard(stage, for: model) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var completed = 0
        let total = model.downloadBytes
        for asset in model.assets {
            try Task.checkCancellation()
            let output = stage.appendingPathComponent(asset.path)
            try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            let suffix = asset.compressed == nil ? "" : ".gz"
            let url = URL(string: "https://huggingface.co/\(model.source)/\(asset.path)\(suffix)")!
            let expected = asset.compressed ?? asset.bytes
            let transfer = Transfer(limit: expected) { [completed] written in
                progress(min(99, (completed + written) * 100 / total))
            }
            let (file, response) = try await session.download(from: url, delegate: transfer)
            defer { try? fm.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CloudError.invalid }
            try Self.validate(file, count: expected, sha: asset.compressedHash ?? asset.hash)
            if asset.compressed != nil {
                var data = Data(count: asset.bytes)
                let ok = data.withUnsafeMutableBytes { bytes in
                    voice_unpack(file.path, bytes.bindMemory(to: UInt8.self).baseAddress, UInt32(asset.bytes))
                }
                guard ok == 1 else { throw CloudError.invalid }
                try data.write(to: output)
                try Self.validate(output, count: asset.bytes, sha: asset.hash)
            } else {
                try fm.moveItem(at: file, to: output)
            }
            completed += expected
            progress(min(99, completed * 100 / total))
        }
        try Task.checkCancellation()
        try discard(target, for: model)
        try fm.moveItem(at: stage, to: target)
    }
}
