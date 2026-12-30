import SwiftUI
import AVFoundation

final class Playback: ObservableObject {
    @Published var id: UUID?
    @Published var fraction = 0.0
    @Published var playing = false
    private var player: AVAudioPlayer?
    private var timer: Timer?
    func stop() {
        timer?.invalidate()
        player?.stop()
        player = nil
        id = nil
        playing = false
        fraction = 0
    }
    func select(_ row:Entry,_ url:URL) throws {
        if row.id != id {
            stop()
            player = try AVAudioPlayer(contentsOf:url)
            id = row.id
        }
    }
    func seek(_ new:Double) { fraction = max(0,min(1,new)); player?.currentTime = fraction * (player?.duration ?? 0) }
    func toggle() {
        guard let player else { return }
        if playing { player.pause(); playing = false; timer?.invalidate(); return }
        playing = player.play()
        timer = Timer.scheduledTimer(withTimeInterval:0.1,repeats:true) { [weak self] _ in
            guard let self,let player = self.player,player.isPlaying else { self?.stop(); return }
            self.fraction = player.currentTime / max(0.01,player.duration)
        }
    }
    static func waveform(_ url: URL) throws -> ([CGFloat],Double) {
        let file = try AVAudioFile(forReading:url)
        let format = file.processingFormat
        let n = file.length
        guard n > 0,let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048) else { throw CloudError.invalid }
        var values = [CGFloat]()
        let start = ContinuousClock.now
        for i in 0..<40 {
            try Task.checkCancellation()
            guard start.duration(to:.now) < .seconds(8) else { throw CancellationError() }
            file.framePosition = min(max(0,n-2048),Int64(i)*n/40)
            try file.read(into:buffer)
            guard let data = buffer.floatChannelData?[0] else { throw CloudError.invalid }
            let peak = UnsafeBufferPointer(start:data,count:Int(buffer.frameLength)).map { abs($0) }.max() ?? 0
            values.append(CGFloat(peak.squareRoot()))
        }
        let maxValue = max(0.01,values.max() ?? 1)
        return (values.map { $0/maxValue },Double(n)/format.sampleRate)
    }
}

final class Peaks: ObservableObject {
    @Published var values = [CGFloat]()
    @Published var duration = 0.0
}

struct AudioStrip: View {
    @ObservedObject var playback: Playback
    @StateObject private var peaks = Peaks()
    let entry:Entry
    let url:URL
    let failure: () -> Void
    var body: some View {
        let selected = playback.id == entry.id
        let playing = selected && playback.playing
        let progress = selected ? playback.fraction : 0
        let time = Int((entry.duration ?? peaks.duration)*(selected ? progress : 1))
        HStack(spacing:10) {
            Button {
                do { try playback.select(entry,url); playback.toggle() } catch { failure() }
            } label: {
                Image(systemName:playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size:31)).foregroundStyle(.tint)
            }.buttonStyle(.plain).accessibilityLabel(playing ? tr("Пауза","Pause") : tr("Воспроизвести","Play"))
            ZStack {
                if peaks.values.isEmpty { Capsule().fill(.secondary.opacity(0.3)).frame(height:3) }
                HStack(spacing:2) {
                    ForEach(peaks.values.indices,id:\.self) { i in
                        Capsule().fill(Double(i)/40 < progress ? Color.accentColor : Color.secondary.opacity(0.6))
                            .frame(height:3+peaks.values[i]*25)
                    }
                }
                Slider(value:Binding(get:{ progress },set:{ value in
                    do { try playback.select(entry,url); playback.seek(value) } catch { failure() }
                })).opacity(0.025).accessibilityLabel(tr("Перемотка","Move playhead"))
            }.frame(height:32)
            Text(String(format:"%d:%02d",time/60,time%60)).monospacedDigit().foregroundStyle(.secondary)
        }.task(id:entry.id) {
            let job = Task.detached(priority:.utility) { try Playback.waveform(url) }
            let result = await withTaskCancellationHandler(operation:{ try? await job.value },onCancel:{ job.cancel() })
            if !Task.isCancelled,let result { peaks.values = result.0; peaks.duration = result.1 }
        }
    }
}

private final class VersionSelection: ObservableObject {
    @Published var index: Int?
}

extension Entry {
    var statusTitle: String? {
        switch status {
        case "interrupted": return tr("Прервано","Interrupted")
        case "failed": return tr("Ошибка распознавания","Transcription failed")
        case "editFailed": return tr("Ошибка обработки","Editing failed")
        case "unchanged": return tr("Правки не нужны","No edits needed")
        case "cancelled": return tr("Отменено","Cancelled")
        case "working","editing": return tr("Обработка…","Editing…")
        default: return nil
        }
    }
}

struct HistoryCard: View {
    @StateObject private var selection = VersionSelection()
    @Environment(\.colorScheme) var colors
    @ObservedObject var app: DictationApp
    let entry:Entry
    let url:URL
    var audio: Bool { FileManager.default.fileExists(atPath:url.path) }
    var expanded: Bool { app.expanded.contains(entry.id) }
    var busy: Bool { app.active != nil || app.unsaved != nil }
    func delete() {
        let alert = NSAlert()
        alert.messageText = tr("Удалить запись вместе с аудио и всеми версиями текста?","Delete recording, audio and all text versions?")
        alert.addButton(withTitle:tr("Отмена","Cancel"))
        alert.addButton(withTitle:tr("Удалить","Delete"))
        guard alert.runModal() == .alertSecondButtonReturn, !busy else { return }
        app.playback.stop()
        do { try app.deleteRecording(entry.id) }
        catch { app.flash(tr("Не удалось удалить запись","Could not delete recording")) }
    }
    func version(_ title:String,_ text:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Button(tr("Скопировать","Copy")) { app.copy(text) }.controlSize(.small)
            }
            Text(text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        }
    }
    @ViewBuilder var actions: some View {
        if audio {
            Button(tr("Распознать ещё раз","Transcribe again")) { app.retry(entry) }
            if entry.source == "Parakeet Ultra" || entry.source == SpeechPackage.tiny.name {
                Button(tr("Распознать в OpenAI","Transcribe with OpenAI")) { app.retry(entry,cloudOnly:true) }.disabled(!app.useCloud)
            }
        }
        if entry.text != nil {
            Button(tr("Обработать оригинал в OpenAI","Edit original with OpenAI")) { app.retry(entry,editOnly:true) }.disabled(!app.useCloud)
            if entry.manual == nil {
                Button(tr("Править текст","Edit text")) {
                    var copy = entry
                    copy.manual = entry.result
                    app.persist(copy)
                    app.expanded.insert(entry.id)
                    selection.index = 2
                }
            } else {
                Button(tr("Убрать ручные правки","Discard manual changes")) {
                    var copy = entry
                    selection.index = nil
                    copy.manual = nil
                    app.persist(copy)
                }
            }
        }
        Divider()
        Button(tr("Удалить…","Delete…"),role:.destructive,action:delete)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(entry.date.formatted(date:.abbreviated,time:.shortened))
                Spacer()
                Text(entry.source ?? "").lineLimit(1)
                Menu { actions } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(busy).accessibilityLabel(tr("Действия с записью","Recording actions"))
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                if audio {
                    AudioStrip(playback:app.playback,entry:entry,url:url) { app.flash(tr("Не удалось воспроизвести","Could not play audio")) }.disabled(app.active != nil)
                }
                if entry.text != nil {
                    Button {
                        if expanded { app.expanded.remove(entry.id) } else { app.expanded.insert(entry.id)
                    selection.index = 2 }
                    } label: { Image(systemName:expanded ? "chevron.up" : "text.alignleft") }
                    .accessibilityLabel(expanded ? tr("Скрыть текст","Hide text") : tr("Показать текст","Show text"))
                } else if audio {
                    Button { app.retry(entry) } label: { Image(systemName:"arrow.clockwise") }
                        .disabled(busy).accessibilityLabel(tr("Распознать","Transcribe"))
                }
            }
            if let status = entry.statusTitle { Text(status).foregroundStyle(.secondary) }
            if expanded,let original = entry.text {
                Divider()
                let current = selection.index ?? (entry.manual != nil ? 2 : entry.processed != nil ? 1 : 0)
                let selected = current == 1 && entry.processed == nil ? 0 : current
                let visible = selected == 2 ? entry.manual ?? entry.processed ?? original : selected == 1 ? entry.processed ?? original : original
                Picker(tr("Версия","Version"),selection:Binding(get:{selected},set:{ selection.index = $0 })) {
                    Text(tr("Распознано","Recognized")).tag(0)
                    if entry.processed != nil { Text(tr("Обработано","Processed")).tag(1) }
                    Text(tr("Правки","Edits")).tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                if selected == 2 {
                    HistoryEditor(text:Binding(get:{app.unsaved?.id == entry.id ? app.unsaved?.manual ?? visible : visible},set:{ value in
                        var copy = entry
                        copy.manual = value
                        app.persist(copy)
                    })).frame(maxWidth:.infinity).disabled(busy).accessibilityLabel(tr("Мои правки","My changes"))
                } else {
                    Text(visible).font(.body).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
                HStack {
                    let copy = Button { app.copy(visible) } label: { Label(tr("Скопировать","Copy"),systemImage:"doc.on.doc") }
                    if let probe = app.check?.historyProbe {
                        copy.buttonStyle(HistoryProbe.CopyStyle(probe:probe))
                    } else { copy }
                    Menu { actions } label: { Image(systemName:"arrow.clockwise") }
                        .fixedSize().disabled(busy).accessibilityLabel(tr("Повторить","Retry"))
                    Spacer()
                    if selected == 1,let model = entry.model { Text(model).font(.caption).foregroundStyle(.secondary) }
                    Button(role:.destructive,action:delete) { Image(systemName:"trash") }
                        .disabled(busy).accessibilityLabel(tr("Удалить запись","Delete recording"))
                }
                if let prior = entry.prior,!prior.isEmpty {
                    DisclosureGroup(tr("Предыдущие версии","Previous versions")) {
                        ForEach(prior.indices,id:\.self) { i in
                            version(prior[i].source ?? tr("Оригинал","Original"),prior[i].text)
                            if let text = prior[i].processed { version(prior[i].model ?? tr("Обработка","Edited"),text) }
                            if let text = prior[i].manual { version(tr("Мои правки","My changes"),text) }
                        }
                    }
                }
            }
        }.padding(16).background(colors == .dark ? Color(red:48/255,green:42/255,blue:61/255) : Color(red:245/255,green:241/255,blue:250/255),in:RoundedRectangle(cornerRadius:18))
        .background {
            if expanded, let probe = app.check?.historyProbe { HistoryProbe.Marker(probe:probe, version:$selection.index) }
        }
    }
}

struct ProcessingPreferences: View {
    @ObservedObject var app: DictationApp
    var body: some View {
        Section(tr("Обработка текста","Text editing")) {
            EditingControls(app:app)
            Text(tr("За проверку и редактирование OpenAI может списать дополнительную плату.","OpenAI may charge separately for checks and edits.")).foregroundStyle(.secondary)
            Button(tr("Обновить модели","Refresh models"),action:app.refreshModels).disabled(app.refresh != nil)
            TextEditor(text:$app.editOptions.prompt).frame(minHeight:90).accessibilityLabel(tr("Промпт","Prompt"))
            Button(tr("Сохранить промпт","Save prompt"),action:app.savePrompt)
                .disabled(!app.editOptions.valid || app.editOptions.prompt == app.savedEdit.prompt)
        }.disabled(!app.canChangeRecognition || !app.useCloud)
        Section(tr("Хранение","Storage")) {
            Stepper(tr("Лимит записей · \(app.history?.limit ?? 100)","Recording limit · \(app.history?.limit ?? 100)"),value:Binding(get:{app.history?.limit ?? 100},set:{
                app.history?.limit = $0
                app.defaults.set($0,forKey:"limit")
                app.objectWillChange.send()
            }),in:1...10000)
            Text(tr("При сохранении следующей записи старые сверх лимита удалятся вместе с аудио и текстом.","Saving the next recording removes older items over this limit, including their audio and text.")).foregroundStyle(.secondary)
        }
    }
}
