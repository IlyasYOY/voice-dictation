import SwiftUI

struct Statistics {
    let count:Int
    let recognized:Int
    let total:Int
    let edited:Int
    let range:String
    let pace:String
    let topModel:String
    let timing:[String:String]
    static let word = try! NSRegularExpression(pattern:#"[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’\-][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*"#)
    static func words(_ value:String?) -> Int {
        guard let value else { return 0 }
        return word.numberOfMatches(in:value,range:NSRange(location:0,length:value.utf16.count))
    }
    static func times(_ values:[Int]) -> String {
        guard !values.isEmpty else { return "—" }
        let mean = Int((Double(values.reduce(0,+))/Double(values.count)).rounded())
        let p90 = values.count >= 10 ? String(values.sorted()[Int(ceil(Double(values.count)*0.9))-1]) : "—"
        return "\(mean) / \(p90)  ·  n=\(values.count)"
    }
    init(_ rows:[Entry]) {
        let saved = rows.prefix(100)
        let complete = saved.filter { $0.text != nil }
        count = saved.count
        recognized = complete.count
        let counts = complete.map { Self.words($0.text) }
        total = counts.reduce(0,+)
        range = counts.isEmpty ? "—" : "\(counts.min()!) / \(Int((Double(total)/Double(counts.count)).rounded())) / \(counts.max()!)"
        let processed = complete.filter { $0.processed != nil }
        edited = processed.count
        let grouped = Dictionary(grouping:processed.compactMap(\.model),by:{$0})
        topModel = grouped.keys.sorted { a,b in grouped[a]!.count == grouped[b]!.count ? a < b : grouped[a]!.count > grouped[b]!.count }.first ?? "—"
        let timed = complete.filter { ($0.duration ?? 0) > 0 }
        let seconds = timed.reduce(0.0) { $0 + ($1.duration ?? 0) }
        func speed(_ final:Bool) -> Int {
            let count = timed.reduce(0) { $0 + Self.words(final ? ($1.processed ?? $1.text) : $1.text) }
            return Int((Double(count)*60/seconds).rounded())
        }
        pace = seconds > 0 ? "\(speed(false)) / \(speed(true))" : "—"
        timing = [
            "OpenAI":Self.times(complete.filter { $0.source == "gpt-transcribe" }.compactMap(\.recognitionMS)),
            "Parakeet":Self.times(complete.filter { $0.source == "Parakeet Ultra" && $0.fallback != true }.compactMap(\.recognitionMS)),
            "TinyASR":Self.times(complete.filter { $0.source == SpeechPackage.tiny.name && $0.fallback != true }.compactMap(\.recognitionMS)),
            tr("OpenAI → локально","OpenAI → local"):Self.times(complete.filter { $0.fallback == true }.compactMap(\.recognitionMS)),
            tr("Обработка","Editing"):Self.times(processed.compactMap(\.editingMS))
        ]
    }
}

struct StatisticsView: View {
    @ObservedObject var app:DictationApp
    var body: some View {
        let stats = Statistics(app.history?.rows ?? [])
        Form {
            Section(tr("Последние 100 записей","Latest 100 recordings")) {
                LabeledContent(tr("Всего / распознано / обработано","Saved / transcribed / edited"),value:"\(stats.count) / \(stats.recognized) / \(stats.edited)")
                LabeledContent(tr("Слов в оригиналах","Original words"),value:String(stats.total))
                LabeledContent(tr("Минимум / среднее / максимум","Min / mean / max"),value:stats.range)
                LabeledContent(tr("Слов в минуту до и после правок","Words per minute before and after editing"),value:stats.pace)
                LabeledContent(tr("Частая модель обработки","Most used editor"),value:stats.topModel)
            }
            Section(tr("Время · среднее / P90 в мс","Time · mean / P90 in ms")) {
                ForEach(stats.timing.keys.sorted(),id:\.self) { key in LabeledContent(key,value:stats.timing[key]!) }
                Text(tr("P90 появится после 10 измерений.","P90 appears after ten measurements.")).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

extension DictationApp {
    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Voice-Dictation.zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK,let url = panel.url, let diagnostics else { return }
        do { try diagnostics.export(to:url); flash(tr("Архив сохранён","Archive saved")) }
        catch { flash(tr("Не удалось сохранить архив","Could not save archive")) }
    }
}

final class Diagnostics {
    enum Event:String,Codable {
        case start, stop, cancel, local, cloud, fallback, editing, edited, skipped, failed, inserted, uncertain, copyOnly, recovery
    }
    struct Record:Codable { let milliseconds:Int64; let event:Event; let method:String?; let issue:InsertionIssue? }
    let file:URL
    private var records:[Record]
    init(_ directory:URL) {
        file = directory.appendingPathComponent("events.json")
        records = (try? JSONDecoder().decode([Record].self,from:Data(contentsOf:file))) ?? []
        prune()
    }
    func record(_ event:Event,method:InsertionMode? = nil,issue:InsertionIssue? = nil) {
        records.append(Record(milliseconds:Int64(Date().timeIntervalSince1970*1000),event:event,method:method?.rawValue,issue:issue))
        prune()
    }
    private func prune() {
        let cutoff = Int64(Date().addingTimeInterval(-7*86400).timeIntervalSince1970*1000)
        records = Array(records.filter { $0.milliseconds >= cutoff }.suffix(8192))
        try? JSONEncoder().encode(records).write(to:file,options:.atomic)
    }
    func export(to destination:URL) throws {
        prune()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:folder) }
        var events = Data()
        for row in records { events.append(try JSONEncoder().encode(row)); events.append(10) }
        try events.write(to:folder.appendingPathComponent("events.jsonl"))
        try JSONEncoder().encode(["version":1,"events":records.count]).write(to:folder.appendingPathComponent("manifest.json"))
        try Data("Voice Dictation · Event codes and Unix time in milliseconds. Local export only.".utf8).write(to:folder.appendingPathComponent("README.txt"))
        let zip = Process()
        zip.currentDirectoryURL = folder
        zip.executableURL = URL(fileURLWithPath:"/usr/bin/zip")
        zip.arguments = ["-q","-X","report.zip","events.jsonl","manifest.json","README.txt"]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        try Data(contentsOf:folder.appendingPathComponent("report.zip")).write(to:destination,options:.atomic)
    }
}
