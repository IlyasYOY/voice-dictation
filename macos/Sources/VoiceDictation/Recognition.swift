import SwiftUI
import ApplicationServices
import FluidAudio

extension DictationApp {
    var offline: Bool { defaults.bool(forKey:"offline") }
    var hasKey: Bool { defaults.bool(forKey:"hasKey") }
    var useCloud: Bool { hasKey && !offline }
    var vault: KeyVault { KeyVault(service:check?.suite ?? "io.github.ilyasyoy.voicedictation.mac") }
    var savedEdit: EditSettings {
        guard let data = defaults.data(forKey:"editing"),let value = try? JSONDecoder().decode(EditSettings.self,from:data) else { return EditSettings() }
        return value
    }
    var canChangeRecognition: Bool {
        active == nil && recording == nil && !stopInProgress && !requestingMic && setup == nil
    }
    var offlineBinding: Binding<Bool> {
        Binding(get:{ self.offline },set:{ value in
            guard self.canChangeRecognition else { return }
            self.setOffline(value)
        })
    }

    // Only the prompt is a draft. Saving another control must not commit or erase it.
    func editBinding<Value>(_ field: WritableKeyPath<EditSettings, Value>) -> Binding<Value> {
        Binding(get:{ self.editOptions[keyPath:field] },set:{ value in
            guard self.canChangeRecognition, self.useCloud else { return }
            var saved = self.savedEdit
            saved[keyPath:field] = value
            guard saved.valid, let data = try? JSONEncoder().encode(saved) else { return }
            self.defaults.set(data,forKey:"editing")
            self.editOptions[keyPath:field] = value
        })
    }
    func savePrompt() {
        guard canChangeRecognition, useCloud, editOptions.valid else { return }
        var saved = savedEdit
        saved.prompt = editOptions.prompt
        guard let data = try? JSONEncoder().encode(saved) else { return }
        defaults.set(data,forKey:"editing")
        cloudNotice = tr("Промпт сохранён","Prompt saved")
        objectWillChange.send()
    }
    func saveKey(remove: Bool) {
        guard active == nil else { return }
        defer { candidate = "" }
        do {
            if remove { try vault.remove() } else { try vault.save(candidate) }
            defaults.set(!remove,forKey:"hasKey")
            dot.refreshPreview()
            cloudNotice = remove ? tr("Ключ удалён","Key removed") : tr("Ключ сохранён в Связке ключей","Key saved in Keychain")
        } catch { cloudNotice = tr("Не удалось изменить ключ","Could not update key") }
    }
    func setOffline(_ value: Bool) {
        defaults.set(value,forKey:"offline")
        dot.refreshPreview()
        if value {
            refresh?.cancel()
            if active != nil && recording == nil { cancel() }
        }
        objectWillChange.send()
    }
    func client() throws -> Cloud {
        guard useCloud else { throw CloudError.disabled }
        if let check {
            guard let mock = check.transport else { throw CloudError.disabled }
            return Cloud(key:"fixture",allowed:{ [defaults] in !defaults.bool(forKey:"offline") },send:mock)
        }
        guard let key = try vault.read() else { throw CloudError.key }
        return Cloud(key:key,allowed:{ [defaults] in !defaults.bool(forKey:"offline") })
    }
    func refreshModels() {
        guard useCloud,refresh == nil else { return }
        refresh = Task { @MainActor in
            defer { self.refresh = nil; self.objectWillChange.send() }
            do {
                let models = try await client().models()
                try Task.checkCancellation()
                choices = models
                cloudNotice = tr("Моделей доступно · \(models.count)","Available models · \(models.count)")
            } catch { cloudNotice = tr("Не удалось обновить модели","Could not refresh models") }
        }
        objectWillChange.send()
    }
    func recognize(_ entry: Entry, token: UUID, cloudOnly: Bool = false, explicitStop: Bool = false, editOnly: Bool = false) {
        guard let history, dictionary != nil else { finish(tr("Не удалось открыть хранилище","Could not open storage")); return }
        let file = history.audio(entry.id)
        let terms = words
        let engine = localModel
        let hints = useCustomWords ? terms : []
        let config = savedEdit
        let online = useCloud
        guard online || !(cloudOnly || editOnly) else { finish(tr("Нет доступа к OpenAI","No OpenAI access")); return }
        let started = ContinuousClock.now
        dot.show(online ? "OpenAI…" : tr("На Mac…","On Mac…"),state:online ? .recognize : .local)
        rebuildMenu()
        task = Task { @MainActor [weak self] in
            guard let self, self.generation == token, !Task.isCancelled else { return }
            var row = entry
            do {
                let api = online ? try self.client() : nil
                if !editOnly {
                    var remote: String?
                    if let api {
                        do {
                            let hint = explicitStop && self.defaults.bool(forKey:"context") ? self.target?.context() : nil
                            remote = try await api.transcribe(file,words:terms,context:hint)
                        } catch {
                            try Task.checkCancellation()
                            guard !cloudOnly,LocalSpeech.store.location(engine) != nil,Self.permitsFallback(error) else { throw error }
                            self.dot.show(tr("На Mac…","On Mac…"),state:.local)
                        }
                    }
                    try Task.checkCancellation()
                    let text: String
                    if let remote { text = remote }
                    else {
                        guard LocalSpeech.store.location(engine) != nil else { throw CloudError.noModel }
                        text = try await LocalSpeech.shared.transcribe(file, words:hints, model:engine)
                    }
                    guard self.generation == token, !Task.isCancelled else { return }
                    guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CloudError.invalid }
                    self.diagnostics?.record(remote != nil ? .cloud : api == nil ? .local : .fallback)
                    row.snapshot()
                    row.processed = nil
                    row.manual = nil
                    row.model = nil
                    row.editingMS = nil
                    row.fallback = remote == nil && api != nil
                    row.text = text
                    row.source = remote == nil ? engine.name : "gpt-transcribe"
                    row.recognitionMS = Self.elapsed(started)
                    row.status = remote != nil && config.enabled ? "editing" : "done"
                    guard self.persist(row) else { return }
                    self.rebuildMenu()
                }
                if editOnly || (config.enabled && row.source == "gpt-transcribe") {
                    guard let api,let original = row.text else { throw CloudError.key }
                    var skip = false
                    if config.decide && !editOnly {
                        self.dot.show(tr("Проверка…","Checking…"),state:.check)
                        self.objectWillChange.send()
                        do { skip = try await api.skip(original) }
                        catch { try Task.checkCancellation() }
                    }
                    try Task.checkCancellation()
                    if skip {
                        self.diagnostics?.record(.skipped)
                        row.status = "unchanged"
                    } else {
                        self.dot.show(tr("Обработка…","Editing…"),state:.edit)
                        self.objectWillChange.send()
                        let editStart = ContinuousClock.now
                        let output = try await api.edit(original,settings:config)
                        guard self.generation == token, !Task.isCancelled else { return }
                        if editOnly { row.snapshot() }
                        self.diagnostics?.record(.edited)
                        row.processed = output
                        row.manual = nil
                        row.editingMS = Self.elapsed(editStart)
                        row.model = config.model
                        row.status = "done"
                    }
                    guard self.persist(row) else { return }
                }
                guard let final = row.result else { throw CloudError.invalid }
                let inline = self.defaults.bool(forKey:"inlineWord")
                let destination = self.target
                let outcome = await destination?.insertAndVerify(final,inlineWord:inline) ?? .skipped
                guard self.generation == token, !Task.isCancelled else {return}
                let reason = destination?.issue ?? self.captureIssue ?? (outcome == .uncertain ? .verification : nil)
                self.diagnostics?.record(outcome == .confirmed ? .inserted : outcome == .uncertain ? .uncertain : .copyOnly,
                                         method:destination?.method,issue:reason)
                switch outcome {
                case .confirmed: self.finish(tr("Текст вставлен","Text inserted"),phase:.inserted)
                case .uncertain:
                    let issue = reason ?? .verification
                    self.finish(issue.description,result:row,phase:issue == .verification ? .notice : .error)
                case .skipped:
                    let summary = reason?.description ?? tr("Текст в истории","Text in history")
                    self.finish(summary,result:row,phase:explicitStop ? .copyReady : nil)
                }
            } catch {
                guard self.generation == token, !Task.isCancelled else { return }
                self.diagnostics?.record(.failed)
                row.status = self.dot.phase == .edit ? "editFailed" : "failed"
                guard self.persist(row) else { return }
                self.finish((error as? CloudError)?.message ?? tr("Ошибка распознавания","Transcription failed"),result:row.text == nil ? nil : row)
            }
        }
    }
    @discardableResult func persist(_ row:Entry) -> Bool {
        guard let history else { return false }
        do {
            try history.save(row)
            if unsaved?.id == row.id { unsaved = nil }
            objectWillChange.send()
            return true
        } catch {
            unsaved = row
            if active != nil { finish(tr("Не удалось сохранить историю","Could not save history")) }
            return false
        }
    }
    func retry(_ entry:Entry, cloudOnly:Bool = false, editOnly:Bool = false) {
        guard active == nil,setup == nil,unsaved == nil,let history,
              var row = history.rows.first(where:{ $0.id == entry.id }),
              useCloud || !(editOnly || cloudOnly) else { return }
        playback.stop()
        clearNotice()
        target = nil
        captureIssue = nil
        active = row
        generation = UUID()
        row.status = editOnly ? "editing" : "working"
        guard persist(row) else { return }
        recognize(row,token:generation,cloudOnly:cloudOnly,editOnly:editOnly)
    }
    static func elapsed(_ start:ContinuousClock.Instant) -> Int {
        let delta = start.duration(to:.now).components
        return Int(delta.seconds)*1000 + Int(delta.attoseconds / 1_000_000_000_000_000)
    }
    static func permitsFallback(_ error:Error) -> Bool {
        if let url = error as? URLError { return url.code != .cancelled }
        return (error as? CloudError)?.permitsFallback == true
    }
}

struct CloudPreferences: View {
    @ObservedObject var app: DictationApp
    var body: some View {
        Section(tr("Распознавание","Recognition")) {
            Toggle(tr("Только на Mac","On this Mac only"),isOn:app.offlineBinding).disabled(!app.canChangeRecognition)
            LocalModelPicker(app: app)
            Text(app.offline ? tr("Запросы к OpenAI отключены.","OpenAI requests are disabled.") :
                    tr("С ключом запись и словарь отправляются в OpenAI. Без ключа или связи работает локальная модель.","With a key, Stop sends audio and vocabulary to OpenAI. Without a key or connection, dictation uses the local model.")).foregroundStyle(.secondary)
            HStack {
                SecureField(app.hasKey ? tr("Новый ключ OpenAI","New OpenAI key") : tr("Ключ OpenAI","OpenAI key"),text:$app.candidate)
                Button(tr("Сохранить","Save")) { app.saveKey(remove:false) }.disabled(app.candidate.isEmpty || app.active != nil)
                if app.hasKey { Button(tr("Забыть","Forget")) { app.saveKey(remove:true) }.disabled(app.active != nil) }
            }
            Link(tr("Биллинг OpenAI","OpenAI billing"),destination:URL(string:"https://platform.openai.com/settings/organization/billing/overview")!)
            if !app.cloudNotice.isEmpty { Text(app.cloudNotice).foregroundStyle(.secondary) }
        }
    }
}
