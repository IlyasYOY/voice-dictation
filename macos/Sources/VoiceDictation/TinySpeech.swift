import CTiny
import Foundation
import FluidAudio

enum TinySpeech {
    private struct Word: Decodable {
        var text: String
        var join: Bool?
    }

    static func transcribe(_ file: URL, folder: URL, words: [String]) throws -> String {
        guard let model = voice_open(folder.path) else { throw CloudError.noModel }
        defer { voice_close(model) }
        let context = words.joined(separator: "\n")
        let audio = try AudioConverter(sampleRate: 16000).resampleAudioFile(file)
        var text = ""
        var start = 0
        while start < audio.count {
            try Task.checkCancellation()
            var end = min(audio.count, start + 320000)
            if end < audio.count {
                var best = Float.infinity
                for offset in stride(from: end - 16000, through: end - 640, by: 640) {
                    let energy = audio[offset..<(offset+640)].reduce(Float(0)) { $0 + abs($1) }
                    if energy < best { best = energy; end = offset + 320 }
                }
            }
            let result = audio.withUnsafeBufferPointer { buffer in
                voice_decode(model, buffer.baseAddress! + start, end - start, context)
            }
            guard let result else { throw CloudError.invalid }
            defer { free(result) }
            let chunks = try JSONDecoder().decode([[Word]].self, from: Data(bytes: result, count: strlen(result)))
            for word in chunks.joined() {
                if !text.isEmpty && word.join != true { text += " " }
                text += word.text
            }
            start = end
        }
        return text
    }
}
