import SwiftUI

// Select the property wrapper explicitly. Some command-line SDKs expose the
// State macro without shipping its compiler plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

extension DictationApp {
    var localModel: SpeechPackage {
        defaults.string(forKey: "speechModel") == SpeechPackage.tiny.rawValue ? .tiny : .parakeet
    }
    var localReady: Bool { LocalSpeech.store.location(localModel) != nil }
    var useCustomWords: Bool { defaults.object(forKey: "localWords") as? Bool ?? true }

    var downloadLabel: String? {
        installing.map { "\($0.name) · \(downloadPercent)%" }
    }
    var showVocabularyPackage: Bool {
        installing == .vocabulary || LocalSpeech.boostingReady || (localModel == .parakeet && useCustomWords)
    }

    var wordsBinding: Binding<Bool> {
        Binding(get: { self.useCustomWords }, set: { value in
            guard self.canChangeRecognition else { return }
            self.defaults.set(value, forKey: "localWords")
            self.objectWillChange.send()
        })
    }

    func choose(_ model: SpeechPackage) {
        guard canChangeRecognition, model != .vocabulary, LocalSpeech.store.location(model) != nil else { return }
        defaults.set(model.rawValue, forKey: "speechModel")
        rebuildMenu()
    }

    func changePackage(_ model: SpeechPackage, remove: Bool = false) {
        guard canChangeRecognition, check == nil || !LocalSpeech.store.legacy else { return }
        let token = UUID()
        downloadID = token
        failedPackage = nil
        if !remove { installing = model; downloadPercent = 0 }
        setup = Task { @MainActor in
            defer { installing = nil; setup = nil; rebuildMenu() }
            do {
                if remove {
                    try await LocalSpeech.shared.uninstall(model)
                    if localModel == model, !localReady {
                        let other: SpeechPackage = model == .tiny ? .parakeet : .tiny
                        if LocalSpeech.store.location(other) != nil { defaults.set(other.rawValue, forKey: "speechModel") }
                    }
                } else {
                    try await LocalSpeech.store.install(model) { [weak self = self] percent in
                        Task { @MainActor in
                            guard let self, self.downloadID == token, self.installing == model,
                                  self.downloadPercent < percent else { return }
                            self.downloadPercent = percent
                        }
                    }
                    if model != .vocabulary && !localReady { defaults.set(model.rawValue, forKey: "speechModel") }
                }
            } catch {
                if !Task.isCancelled { failedPackage = model }
            }
        }
        rebuildMenu()
    }
}

struct LocalModelPicker: View {
    @ObservedObject var app: DictationApp
    @ViewState private var expanded = false
    @ViewState private var details: SpeechPackage?
    @ViewState private var deleting: SpeechPackage?
    private let store = LocalSpeech.store

    private func caption(_ model: SpeechPackage) -> String {
        let installed = store.location(model)
        let bytes = installed.map { store.bytes(model, at: $0) } ?? model.downloadBytes
        let size = String(format: "%.1f MiB", Double(bytes) / 1048576)
        let status: String
        if app.installing == model { status = "\(app.downloadPercent)%" }
        else if app.failedPackage == model { status = tr("Ошибка","Failed") }
        else if installed == nil { status = tr("Не загружена","Not installed") }
        else if installed != store.managed(model) { status = tr("Общая","Shared") }
        else { status = tr("Готова","Ready") }
        return [size, model == .vocabulary ? nil : tr("WER 6,1%¹","WER 6.1%¹"), status].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private func title(_ model: SpeechPackage) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.name).fontWeight(.medium)
            Text(caption(model)).font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func row(_ model: SpeechPackage) -> some View {
        let folder = store.location(model)
        HStack(spacing: 8) {
            if folder != nil && model != .vocabulary {
                Button { app.choose(model) } label: {
                    HStack { title(model); Spacer()
                        Image(systemName: app.localModel == model ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!app.canChangeRecognition)
                    .accessibilityIdentifier("choose-" + model.rawValue)
            } else {
                title(model)
                Spacer()
                if app.installing == model {
                    Button { app.setup?.cancel() } label: { Image(systemName: "xmark.circle") }
                        .help(tr("Отменить","Cancel")).accessibilityIdentifier("cancel-model")
                } else if folder == nil {
                    Button { app.changePackage(model) } label: {
                        Image(systemName: app.failedPackage == model ? "arrow.clockwise" : "arrow.down.circle")
                    }.disabled(!app.canChangeRecognition).help(tr("Скачать","Download"))
                        .accessibilityIdentifier("download-" + model.rawValue)
                }
            }
            Menu {
                Button(tr("Подробности","Details")) { details = details == model ? nil : model }
                if folder == store.managed(model) {
                    Button(tr("Удалить…","Delete…"), role: .destructive) { deleting = model }
                        .disabled(!app.canChangeRecognition)
                }
            } label: { Text("⋮").font(.system(size: 17, weight: .semibold)).frame(width: 16, height: 20) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("Ещё","More"))
        }
        if app.installing == model { ProgressView(value: Double(app.downloadPercent), total: 100) }
        if details == model {
            VStack(alignment: .leading, spacing: 4) {
                if let folder {
                    Text(tr("На диске","On disk") + " · \(store.bytes(model, at: folder)) " + tr("байт","bytes"))
                    if folder != store.managed(model) {
                        Text(tr("Общий кэш FluidAudio. Приложение не удаляет эти файлы.","Shared FluidAudio cache. This app cannot delete these files."))
                    }
                } else { Text(tr("Загрузка","Download") + " · \(model.downloadBytes) " + tr("байт","bytes")) }
                if model != .vocabulary {
                    let hits = model == .tiny ? 2 : 4
                    Text(tr("¹ 12 синтетических фраз · 4 ошибки на 66 слов. Чем ниже WER, тем лучше.",
                            "¹ 12 synthetic clips · 4 errors in 66 words. Lower WER is better."))
                    Text(tr("RU 0% · EN 8% · смешанные 8,7%", "RU 0% · EN 8% · mixed 8.7%"))
                    Text(tr("Словарь · найдено \(hits)/6, ложных срабатываний 0/6.",
                            "Custom words · \(hits)/6 found, 0/6 false positives."))
                }
                if model == .tiny {
                    Text(tr("Apple M6 · пик RSS процесса 332 МиБ · медиана 123 мс · RTF 0,046 со словарём.",
                            "Apple M6 · peak app RSS 332 MiB · median 123 ms · RTF 0.046 with custom words."))
                    Text(tr("Альтернативная модель · RU, EN, UK. Один язык на фрагмент. Без испанского.","Alternative model · RU, EN, UK. One language per segment. No Spanish."))
                } else if model == .parakeet {
                    Text(tr("Apple M6 · пик RSS процесса 1346 МиБ · медиана 1391 мс с CTC. RTF 1,758 с первым запуском CTC (42 с), затем 0,510.",
                            "Apple M6 · peak app RSS 1346 MiB · median 1391 ms with CTC. RTF 1.758 including first CTC use (42 s), then 0.510."))
                    Text(tr("CTC сверяет с аудио только термины латиницей (ASCII).","The optional CTC model checks ASCII terms against audio."))
                }
            }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { expanded.toggle() } label: {
                HStack {
                    title(app.localModel)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("local-models")
            if !expanded, let download = app.downloadLabel, app.installing != app.localModel {
                Text(download).font(.caption).foregroundStyle(.secondary)
            }
            if expanded {
                Divider()
                row(.parakeet)
                row(.tiny)
                Text(tr("¹ WER на 12 синтетических фразах. Меньше — лучше.",
                        "¹ WER on 12 synthetic clips. Lower is better."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle(tr("Использовать словарь","Use custom words"), isOn: app.wordsBinding).disabled(!app.canChangeRecognition).accessibilityIdentifier("local-words")
                if app.showVocabularyPackage {
                    row(.vocabulary)
                    Text(tr("Для Ultra · только латиница (ASCII)", "For Ultra · ASCII terms only"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.padding(.vertical, 3)
        .alert(tr("Удалить модель?","Remove model?"), isPresented: Binding(get: { deleting != nil }, set: {
            if !$0 { deleting = nil }
        }), presenting: deleting) { model in
            Button(tr("Удалить","Delete"), role: .destructive) { app.changePackage(model, remove: true) }
            Button(tr("Отмена","Cancel"), role: .cancel) {}
        } message: { model in
            Text(model.name + " · " + tr("Записи, словарь и режим распознавания сохранятся.","Recordings, custom words and recognition mode will be kept."))
        }
    }
}
