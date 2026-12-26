import AppKit
import SwiftUI
import ApplicationServices
import AVFoundation
import Carbon
import FluidAudio

struct Hotkey: Codable, Equatable {
    let code: UInt32
    let mods: UInt32
    var name: String?
    var needsConfirmation: Bool { mods & UInt32(cmdKey | controlKey | optionKey) == 0 }
    var isPlainEscape: Bool { code == UInt32(kVK_Escape) && mods == 0 }
    init(code: UInt32, mods: UInt32) { self.code = code; self.mods = mods }
    init(_ event: NSEvent) {
        code = UInt32(event.keyCode)
        name = event.charactersIgnoringModifiers?.uppercased()
        let flags = event.modifierFlags
        mods = (flags.contains(.command) ? UInt32(cmdKey) : 0)
             | (flags.contains(.control) ? UInt32(controlKey) : 0)
             | (flags.contains(.option) ? UInt32(optionKey) : 0)
             | (flags.contains(.shift) ? UInt32(shiftKey) : 0)
    }
}

// AppKit state is main-thread confined; recognition and recorder callbacks dispatch back to main.
final class DictationApp: NSObject, NSApplicationDelegate, ObservableObject, @unchecked Sendable {
    @Published var candidate = ""
    @Published var choices = EditSettings.models
    @Published var cloudNotice = ""
    @Published var editOptions = EditSettings()
    var refresh: Task<Void,Never>?
    @Published var expanded = Set<UUID>()
    @Published var unsaved: Entry?
    let playback = Playback()
    var actions: NSMenu?
    var diagnostics: Diagnostics?
    var home: NSWindow!
    enum Detail { case statistics, preferences }
    @Published private(set) var detail: Detail?
    func showDetail(_ page: Detail?) {
        guard detail != page else { return }
        if detail == .preferences {
            candidate = ""
            cancelShortcutCapture()
        }
        if page != nil { playback.stop() }
        detail = page
    }
    @Published var dictationFraction = PaneDivider.initial
    @Published var pane = 0
    @Published var secondary = 1
    @Published var message = ""
    @Published var elapsedSeconds = 0
    @Published var words: [String] = []
    var dictionary: Vocabulary?
    @Published var draft = ""
    @Published var editing: String?
    @Published var problem = ""
    var firstLaunch = false
    let dot = DotPanel()
    let quick = QuickPanel()
    let defaults: UserDefaults
    let check: UICheck?
    @Published private(set) var shortcutCapture: ShortcutCapture?
    var copyID: UUID?
    @Published var requestingMic = false
    init(check: UICheck? = nil) {
        self.check = check
        defaults = check?.defaults ?? .standard
        super.init()
        defaults.register(defaults: ["replaceSelection": true, "dictationFraction": PaneDivider.initial])
        dictationFraction = defaults.double(forKey:"dictationFraction")
    }
    var history: History?
    var recording: Recording?
    var task: Task<Void, Never>?
    var setup: Task<Void, Never>?
    var active: Entry?
    var generation = UUID()
    var insertionMode: InsertionMode {
        get {InsertionMode(rawValue:defaults.string(forKey:"insertionMode") ?? "") ?? .automatic}
        set {
            guard active == nil && !requestingMic else {return}
            defaults.set(newValue.rawValue,forKey:"insertionMode")
            dot.refreshPreview()
            objectWillChange.send()
        }
    }
    var captureIssue:InsertionIssue?
    var target: Insertion?
    var accessTimer: Timer?
    private var notice: DispatchWorkItem?
    private var noticeToken: UUID?
    private var copyReadyText: String?
    struct BindingInfo {
        let shortcut: Hotkey
        let id: UInt32
        let ref: EventHotKeyRef
    }
    private(set) var keys: [ShortcutMode: BindingInfo] = [:]
    var escape: EventHotKeyRef?
    var nextHotkeyId: UInt32 = 1
    var handler: EventHandlerRef?
    var stopInProgress = false
    private var pressed = Set<UInt32>()
    private var recordingKey: UInt32?
    var recordingWhileHeld: Bool { recordingKey != nil && recordingKey == keys[.hold]?.id && recording != nil }
    var recordingByPress: Bool { recordingKey != nil && recordingKey == keys[.press]?.id && recording != nil }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if check == nil {
            Self.importPreferences(into: defaults, legacy: defaults.persistentDomain(forName: "io.github.ilyasyoy.klyaksa.mac.prototype") ?? [:])
        }
        editOptions = savedEdit
        quick.connect(self)
        firstLaunch = !defaults.bool(forKey: "introComplete")
        installMenus()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        do { history = try History(location: check?.storage ?? support.appendingPathComponent("Klyaksa Prototype", isDirectory: true)) }
        catch { flash(tr("История недоступна","History unavailable")) }
        if defaults.integer(forKey:"limit") > 0 { history?.limit = defaults.integer(forKey:"limit") }
        if let location = history?.location {
            diagnostics = Diagnostics(location)
            do {
                dictionary = try Vocabulary(directory: location)
                words = dictionary!.terms
            } catch { message = tr("Не удалось открыть словарь","Could not open vocabulary") }
        }
        dot.connect(self)
        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let event, let user else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x4B4C594B else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<DictationApp>.fromOpaque(user).takeUnretainedValue()
            let id = key.id, down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async { controller.onKey(id, down: down) }
            return noErr
        }, events.count, &events, pointer, &handler)
        for mode in ShortcutMode.allCases {
            guard let data = defaults.data(forKey:mode.storageKey),
                  let key = try? JSONDecoder().decode(Hotkey.self, from:data) else { continue }
            let result = register(key,mode:mode)
            if result != noErr { flash(Hotkey.failureMessage(result)) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(focusChanged),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(focusChanged),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(focusChanged),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(resumePanel),
            name:NSWorkspace.sessionDidBecomeActiveNotification,object:nil)
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(resumePanel),
            name:Notification.Name("com.apple.screenIsUnlocked"),object:nil)
        rebuildMenu()
        openMain()
        if firstLaunch { openPreferences() }
        if let check { Task { @MainActor in await check.run(self) } }
    }
    @objc func focusChanged(_ note: Notification) {
        if target != nil {captureIssue = .focus}
        target?.invalidate(.focus)
        target = nil
        if note.name == NSWorkspace.sessionDidResignActiveNotification || note.name.rawValue == "com.apple.screenIsLocked" {
            pressed.removeAll()
            if recording != nil { retainInterrupted() } else if active != nil { cancel() }
            quick.hide()
            if dot.phase == .copyReady {
                clearNotice()
                dot.hide()
                objectWillChange.send()
            }
            dot.stopPreview()
            dot.panel.orderOut(nil)
        } else {
            dot.refreshPreview()
        }
    }
    @objc private func resumePanel(_ note:Notification) {
        if active == nil && dot.pinned { dot.hide() }
    }
    func applicationDidBecomeActive(_ notification: Notification) { objectWillChange.send() }
    func applicationDidResignActive(_ notification: Notification) {
        cancelShortcutCapture()
        playback.stop()
    }
    func applicationWillTerminate(_ notification: Notification) {
        dot.stopPreview()
        TemporaryPaste.finishPending()
        quick.remove()
        if recording != nil { retainInterrupted() }
        task?.cancel()
    }
    func onKey(_ id: UInt32, down: Bool) {
        if id == UInt32.max { if down && escape != nil { cancel() }; return }
        guard let mode = keys.first(where:{ $0.value.id == id })?.key else { return }
        if down {
            guard pressed.insert(id).inserted else { return }
            if shortcutCapture != nil {
                // Registered combinations arrive via Carbon rather than keyDown.
                if let key = keys[mode]?.shortcut { captureShortcut(key) }
                return
            }
            // Only the shortcut that started a recording may stop it.
            if recording != nil {
                if mode == .press && recordingKey == id { stop() }
                return
            }
            guard active == nil else { return }
            toggle()
            if recording != nil {
                recordingKey = id
                objectWillChange.send()
            }
        } else {
            guard pressed.remove(id) != nil else { return }
            if mode == .hold && recordingKey == id && recording != nil { stop() }
        }
    }
    func register(_ key: Hotkey, mode: ShortcutMode = .hold) -> OSStatus {
        guard active == nil, handler != nil else { return OSStatus(eventNotHandledErr) }
        for (used,binding) in keys where binding.shortcut.code == key.code && binding.shortcut.mods == key.mods {
            return used == mode ? noErr : OSStatus(eventHotKeyExistsErr)
        }
        var replacement: EventHotKeyRef?
        let id = nextHotkeyId
        nextHotkeyId += 1
        let result = RegisterEventHotKey(key.code, key.mods, EventHotKeyID(signature: 0x4B4C594B, id: id),
                                         GetApplicationEventTarget(), 0, &replacement)
        guard result == noErr else { return result }
        guard let replacement else { return OSStatus(eventHotKeyInvalidErr) }
        if let previous = keys[mode] {
            let release = UnregisterEventHotKey(previous.ref)
            guard release == noErr else {
                UnregisterEventHotKey(replacement)
                return release
            }
            pressed.remove(previous.id)
        }
        keys[mode] = BindingInfo(shortcut:key,id:id,ref:replacement)
        saveShortcut(mode)
        return noErr
    }
    private func saveShortcut(_ mode: ShortcutMode) {
        if let binding = keys[mode] {
            defaults.set(try? JSONEncoder().encode(binding.shortcut),forKey:mode.storageKey)
        } else {
            defaults.removeObject(forKey:mode.storageKey)
        }
    }
    func swapShortcuts() {
        guard active == nil, shortcutCapture == nil, !keys.isEmpty else { return }
        let hold = keys[.hold]
        keys[.hold] = keys[.press]
        keys[.press] = hold
        for mode in ShortcutMode.allCases { saveShortcut(mode) }
        rebuildMenu()
    }
    func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }
    func rebuildMenu() {
        quick.setRecording(recording != nil)
        let menu = NSMenu()
        menu.autoenablesItems = false
        let busy = active != nil && recording == nil
        let button = item(busy ? tr("Распознавание…","Transcribing…") : recording == nil ? tr("Начать диктовку","Start dictation") : tr("Остановить и распознать","Stop and transcribe"), #selector(toggle))
        button.isEnabled = !busy && setup == nil
        menu.addItem(button)
        if active != nil { menu.addItem(item(tr("Отменить диктовку","Cancel dictation"), #selector(cancel))) }
        menu.addItem(.separator())
        if let history, !history.rows.isEmpty {
            if let latest = history.rows.first(where: { $0.text != nil }) {
                let copy = item(tr("Скопировать последний текст","Copy latest text"), #selector(copyEntry(_:)))
                copy.representedObject = latest.id.uuidString
                menu.addItem(copy)
            }
            let recent = NSMenu(title: tr("История","History"))
            let parent = NSMenuItem(title: tr("История","History"), action: nil, keyEquivalent: "")
            parent.submenu = recent
            for entry in history.rows {
                let timestamp = entry.date.formatted(date: .omitted, time: .shortened)
                let preview = entry.text.map { String($0.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(50)) } ?? tr("Аудио без текста","Audio without text")
                let row = NSMenuItem(title: timestamp + " · " + preview, action: nil, keyEquivalent: "")
                let actions = NSMenu()
                if entry.text != nil {
                    let copy = item(tr("Скопировать текст","Copy text"), #selector(copyEntry(_:)))
                    copy.representedObject = entry.id.uuidString; actions.addItem(copy)
                }
                let audio = item(tr("Открыть аудио","Open audio"), #selector(playEntry(_:)))
                audio.representedObject = entry.id.uuidString; actions.addItem(audio)
                row.submenu = actions; recent.addItem(row)
            }
            menu.addItem(parent)
        }
        for mode in ShortcutMode.allCases {
            let label = keys[mode]?.shortcut.title ?? tr("Назначить","Assign")
            let entry = item(mode.title + " · " + label + "…",mode == .hold ? #selector(configure) : #selector(configurePress))
            entry.isEnabled = active == nil
            menu.addItem(entry)
        }
        let model = item(LocalSpeech.installed ? tr("Parakeet Ultra · на Mac","Parakeet Ultra · on Mac") : tr("Скачать Parakeet Ultra…","Download Parakeet Ultra…"), #selector(downloadModel))
        model.isEnabled = !LocalSpeech.installed && active == nil && setup == nil
        menu.addItem(model)
        let word = item(tr("Одно слово внутри текста — со строчной и без точки","Lowercase a single word inside text and drop its period"), #selector(toggleWord))
        word.state = defaults.bool(forKey: "inlineWord") ? .on : .off
        word.isEnabled = active == nil
        menu.addItem(word)
        menu.addItem(item(AXIsProcessTrusted() ? tr("Вставка в редакторы разрешена","Editor access granted") : tr("Разрешить вставку в редакторы…","Allow editor insertion…"), #selector(accessibility)))
        menu.addItem(.separator())
        menu.addItem(item(tr("Статистика","Statistics"),#selector(statistics)))
        actions = menu
        NSApp.mainMenu?.item(withTag: 20)?.submenu = menu
        objectWillChange.send()
    }
    @objc func panelAction() {
        if dot.phase == .error { openHistory() }
        else if dot.phase.processing { openMain() }
        else { dictationButtonAction() }
    }
    func dictationButtonAction() {
        if dot.phase == .copyReady { copyReadyResult() }
        else { toggle() }
    }
    func pin(_ pinned: Bool) {
        defaults.set(pinned,forKey:"pinned")
        if active == nil { clearNotice(); dot.hide() }
        objectWillChange.send()
    }
    @objc func toggleWord() {
        defaults.set(!defaults.bool(forKey: "inlineWord"), forKey: "inlineWord")
        rebuildMenu()
    }
    func clearShortcut(_ mode:ShortcutMode) {
        guard active == nil else { return }
        if let old = keys[mode] {
            guard UnregisterEventHotKey(old.ref) == noErr else { return }
            pressed.remove(old.id)
        }
        keys[mode] = nil
        saveShortcut(mode)
        rebuildMenu()
    }
    @objc func configure() { configureShortcut(.hold) }
    @objc func configurePress() { configureShortcut(.press) }
    func configureShortcut(_ mode:ShortcutMode) {
        guard active == nil else { return }
        openPreferences()
        shortcutCapture = ShortcutCapture(mode:mode)
    }

    func handleShortcutCapture(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, shortcutCapture != nil else { return false }
        if !event.isARepeat { captureShortcut(Hotkey(event)) }
        return true
    }

    private func captureShortcut(_ key: Hotkey) {
        guard var capture = shortcutCapture else { return }
        capture.pending = key
        capture.error = nil
        shortcutCapture = capture
    }

    @objc func cancelShortcutCapture() {
        if shortcutCapture != nil { shortcutCapture = nil }
    }

    func saveShortcutCapture() {
        guard var capture = shortcutCapture, let key = capture.pending else { return }
        let result = register(key, mode:capture.mode)
        if result == noErr {
            cancelShortcutCapture()
            rebuildMenu()
        } else {
            capture.error = Hotkey.failureMessage(result) + " " +
                tr("Прежнее сочетание не изменено.","Previous shortcut unchanged.")
            shortcutCapture = capture
        }
    }
    @objc func accessibility() {
        if AXIsProcessTrusted() { flash(tr("Вставка разрешена","Access granted")); return }
        let alert = NSAlert()
        alert.messageText = tr("Вставка в редакторы","Editor insertion")
        alert.informativeText = tr("«Универсальный доступ» позволяет проверить положение курсора и вставить текст. Без разрешения останутся запись, история и кнопка «Скопировать».","Accessibility lets Voice Dictation check the cursor and insert text. Recording, history and Copy work without access.")
        alert.addButton(withTitle: tr("Продолжить","Continue"))
        alert.addButton(withTitle: tr("Показать в Finder","Show in Finder"))
        alert.addButton(withTitle: tr("Отмена","Cancel"))
        let choice = alert.runModal()
        if choice == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            return
        }
        guard choice == .alertFirstButtonReturn else { return }
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    @objc func downloadModel() {
        guard setup == nil, active == nil else { return }
        guard !LocalSpeech.installed else { flash(tr("Parakeet Ultra уже скачана","Parakeet Ultra is already installed")); return }
        let alert = NSAlert()
        alert.messageText = tr("Скачать Parakeet Ultra?","Download Parakeet Ultra?")
        alert.informativeText = tr("Около 630 МБ. Скачивается только модель; аудио и текст не отправляются.","About 630 MB. Only the model is downloaded. Audio and text stay on this device.")
        alert.addButton(withTitle: tr("Скачать","Download")); alert.addButton(withTitle: tr("Отмена","Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearNotice()
        dot.show(tr("Загрузка модели…","Downloading model…"))
        setup = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setup = nil; self.rebuildMenu() }
            do { try await LocalSpeech.download(); self.flash(tr("Parakeet Ultra готова","Parakeet Ultra is ready")) }
            catch { self.flash(tr("Не удалось скачать модель","Could not download model")) }
        }
    }
    @objc func copyEntry(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw), let text = history?.rows.first(where: { $0.id == id })?.result else { return }
        copy(text)
    }
    @objc func copyResult() {
        if dot.phase == .copyReady { copyReadyResult(); return }
        guard let id = copyID, let text = history?.rows.first(where: { $0.id == id })?.result else { return }
        copy(text)
    }
    private func copyReadyResult() {
        guard active == nil, setup == nil, !requestingMic, let id = copyID, let text = copyReadyText else { return }
        guard history?.rows.contains(where: { $0.id == id }) == true else {
            dismissCopyNotice(for:id)
            return
        }
        copy(text, showCheck:true)
    }

    private func dismissCopyNotice(for id: UUID) {
        guard copyID == id, dot.phase == .copyReady else { return }
        copyID = nil
        clearNotice()
        dot.hide()
        objectWillChange.send()
    }

    func deleteRecording(_ id: UUID) throws {
        try history?.delete(id)
        expanded.remove(id)
        dismissCopyNotice(for:id)
        rebuildMenu()
    }
    func copy(_ text: String, showCheck: Bool = false) {
        let board = check?.pasteboard ?? .general
        board.clearContents()
        let written = board.setString(text, forType: .string)
        flash(written ? tr("Текст скопирован","Text copied") : tr("Не удалось скопировать","Could not copy"),
              phase:written && showCheck ? .inserted : nil)
    }
    func clearNotice() {
        notice?.cancel()
        notice = nil
        noticeToken = nil
        copyReadyText = nil
    }
    @objc func playEntry(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw), let history else { return }
        NSWorkspace.shared.open(history.audio(id))
    }
    func flash(_ text: String, result: Entry? = nil, phase: Phase? = nil) {
        guard active == nil else { return }
        message = text
        copyID = result?.id
        clearNotice()
        let error = [tr("Нет ","No "), tr("Ошибка","Error"), tr("Не удалось","Could not"), tr("Аудио сохранено","Audio saved"), tr("Проверь","Check"), tr("История недоступна","History unavailable")].contains { text.hasPrefix($0) }
        var state = phase ?? (error ? .error : .notice)
        if state == .copyReady {
            copyReadyText = result?.result
            if copyReadyText == nil { state = .notice }
        }
        dot.show(state == .inserted ? "✓  " + text : text, result:result?.result,state:state)
        let token = UUID()
        noticeToken = token
        let next = DispatchWorkItem { [weak self] in
            guard let self, self.noticeToken == token else { return }
            self.clearNotice()
            self.dot.hide()
            self.objectWillChange.send()
        }
        notice = next
        DispatchQueue.main.asyncAfter(deadline: .now() + (result == nil ? 3.2 : 8), execute: next)
        objectWillChange.send()
    }
    @objc func toggle() {
        guard !stopInProgress, !requestingMic else { return }
        if recording != nil { stop(); return }
        guard active == nil, setup == nil, unsaved == nil else { return }
        guard history != nil else { flash(tr("История недоступна","History unavailable")); return }
        cancelShortcutCapture()
        candidate = ""
        if let check {
            if check.denied { microphoneDenied() } else { start() }
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: start()
        case .notDetermined:
            requestingMic = true
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.requestingMic = false
                    if granted { self?.flash(tr("Микрофон готов · нажми ещё раз","Microphone ready · press again")) }
                    else { self?.microphoneDenied() }
                }
            }
        default: microphoneDenied()
        }
    }
    func microphoneDenied() {
        let alert = NSAlert()
        alert.messageText = tr("Нет доступа к микрофону","No microphone access")
        alert.informativeText = tr("Открой «Системные настройки» → «Конфиденциальность и безопасность» → «Микрофон» и разреши запись для Voice Dictation.","Open System Settings → Privacy & Security → Microphone and allow Voice Dictation.")
        alert.addButton(withTitle: tr("Закрыть","Close"))
        NSApp.activate()
        alert.runModal()
    }
    func start() {
        guard let history else { return }
        playback.stop()
        clearNotice()
        let entry = Entry(id: UUID(), date: Date(), text: nil)
        let file = history.audio(entry.id)
        do {
            try history.begin(entry)
            captureIssue = nil
            if let check {
                recording = try check.record(to: file)
                target = check.insertion?()
            } else {
                let original = Editor.capture(allowReplacement:defaults.bool(forKey:"replaceSelection"),mode:insertionMode)?.insertion()
                if original == nil { captureIssue = AXIsProcessTrusted() ? .unsupported : .permission }
                let mic = try Microphone(file)
                recording = .mic(mic)
                target = original
            }
            message = ""
            diagnostics?.record(.start)
            elapsedSeconds = 0
            active = entry
            generation = UUID()
            var esc: EventHotKeyRef?
            if !keys.values.contains(where:{ $0.shortcut.isPlainEscape }) && handler != nil &&
                RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x4B4C594B, id: UInt32.max),
                                    GetApplicationEventTarget(), 0, &esc) == noErr { escape = esc }
            accessTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.target?.validate()
                if let recording = self.recording {
                    if let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size >= 19_950_000 {
                        self.stop(explicit:false)
                        return
                    }
                    let elapsed = Int(max(0,-entry.date.timeIntervalSinceNow))
                    if elapsed != self.elapsedSeconds { self.elapsedSeconds = elapsed }
                    if case .mic(let mic) = recording {
                        let state = mic.writer.state
                        if state.failed || !mic.running { self.retainInterrupted(); return }
                        if state.capped || elapsed >= 1800 { self.stop(explicit:false); return }
                    }
                }
            }
            if let accessTimer { RunLoop.main.add(accessTimer, forMode: .common) }
            dot.show(escape != nil ? tr("Запись   ·   Esc для отмены","Recording · Esc to cancel") : tr("Запись   ·   отмена в меню","Recording · cancel in menu"), recording: true); rebuildMenu()
        } catch {
            target = nil
            try? history.delete(entry.id)
            flash(tr("Не удалось начать запись","Could not start recording"))
        }
    }
    func retainInterrupted() {
        guard var entry = active, let mic = recording else { return }
        recording = nil
        mic.stop()
        entry.status = "interrupted"
        try? history?.save(entry)
        finish(tr("Аудио сохранено · запись прервана","Audio saved · recording interrupted"))
    }
    func stop(explicit: Bool = true) {
        guard var entry = active, let history, let mic = recording, !stopInProgress else { return }
        stopInProgress = true
        recording = nil
        let finalized = mic.stop()
        stopInProgress = false
        guard finalized else {
            entry.status = "interrupted"
            if persist(entry) { finish(tr("Аудио сохранено · запись прервана","Audio saved · recording interrupted")) }
            return
        }
        diagnostics?.record(.stop)
        entry.duration = try? AVAudioPlayer(contentsOf:history.audio(entry.id)).duration
        entry.status = "working"
        guard persist(entry) else { return }
        let token = generation
        recognize(entry, token: token, explicitStop: explicit)
    }
    @objc func cancel() {
        guard let entry = active else { return }
        diagnostics?.record(.cancel)
        if let mic = recording {
            recording = nil; mic.stop()
            do { try history?.delete(entry.id) } catch { finish(tr("Не удалось удалить запись","Could not delete recording")); return }
        } else if var row = history?.rows.first(where: { $0.id == entry.id }) {
            row.status = "cancelled"
            try? history?.save(row)
        }
        finish(tr("Отменено","Cancelled"))
    }
    func finish(_ summary: String, result: Entry? = nil, phase: Phase? = nil) {
        recordingKey = nil
        generation = UUID(); active = nil; target = nil
        task?.cancel(); task = nil
        accessTimer?.invalidate(); accessTimer = nil
        if let escape { UnregisterEventHotKey(escape); self.escape = nil }
        flash(summary, result: result, phase:phase); rebuildMenu()
    }
}

actor LocalSpeech {
    static let shared = LocalSpeech()
    static let directory = AsrModels.defaultCacheDirectory(for: .ultra)
    static var installed: Bool { AsrModels.modelsExist(at: directory, version: .ultra) }
    static func download() async throws {
        _ = try await AsrModels.download(to: directory, version: .ultra)
        _ = try await shared.warm()
    }

    func uninstall() throws {
        guard !busy, Self.installed, Self.directory.deletingLastPathComponent().lastPathComponent == "Models",
              Self.directory.lastPathComponent.lowercased().contains("ultra") else { throw CloudError.noModel }
        manager = nil
        try FileManager.default.trashItem(at:Self.directory,resultingItemURL:nil)
    }
    private var manager: AsrManager?
    private var busy = false
    private func warm() throws -> AsrManager {
        if let manager { return manager }
        // loadLocal does not download, even for an incomplete/corrupt cache.
        let models = try AsrModels.loadLocal(from: Self.directory, version: .ultra)
        let asr = AsrManager(models: models)
        manager = asr
        return asr
    }
    static let boostDirectory = CtcModels.defaultCacheDirectory()
    static var boostingReady: Bool {
        CtcModels.modelsExist(at:boostDirectory) &&
        FileManager.default.fileExists(atPath:boostDirectory.appendingPathComponent("tokenizer.json").path)
    }
    private(set) var scoringRuns = 0
    private var ctc:CtcModels?
    func transcribe(_ file: URL, words:[String] = []) async throws -> String {
        guard !busy else { throw CancellationError() }
        busy = true
        defer { busy = false }
        let asr = try warm()
        var state = try TdtDecoderState()
        let result = try await asr.transcribe(file, decoderState:&state)
        guard !words.isEmpty, Self.boostingReady, let timing = result.tokenTimings, !timing.isEmpty else { return result.text }
        try Task.checkCancellation()
        do {
            if ctc == nil { ctc = try await CtcModels.loadDirect(from:Self.boostDirectory) }
            guard let ctc else { return result.text }
            let tokenizer = try await CtcTokenizer.load(from:Self.boostDirectory)
            let terms = words.compactMap { text -> CustomVocabularyTerm? in
                let tokens = tokenizer.encode(text)
                return tokens.isEmpty ? nil : CustomVocabularyTerm(text:text,ctcTokenIds:tokens)
            }
            guard !terms.isEmpty else { return result.text }
            let session = try await VocabularyBoostingSession(vocabulary:CustomVocabularyContext(terms:terms),ctcModels:ctc)
            try Task.checkCancellation()
            let audio = try AudioConverter(sampleRate:16000).resampleAudioFile(file)
            let rescored = await session.rescore(text:result.text,tokenTimings:timing,audioSamples:audio)
            scoringRuns += 1
            return rescored?.text ?? result.text
        } catch {
            try Task.checkCancellation()
            return result.text
        }
    }
}

if CommandLine.arguments.dropFirst().first == "--check-access" {
    print("AX=\(AXIsProcessTrusted()) post=\(CGPreflightPostEventAccess()) capture=\(CGPreflightScreenCaptureAccess())")
} else if CommandLine.arguments.contains("--self-test") {
    if Bundle.main.bundleURL.pathExtension == "app" {
        precondition(Preferences.appVersion?.isEmpty == false, "Missing version in Settings")
    }
    try MainActor.assumeIsolated { try checkHistoryLayout() }
    do {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:nil)
        defer { try? FileManager.default.removeItem(at:folder) }
        let vocabulary = try Vocabulary(directory:folder)
        try vocabulary.update(nil,value:"Café")
        let sharedFixture = Data("\u{FEFF} CAFE\u{301} \r\nдве строки\r\n\u{00A0}\r\nДВЕ СТРОКИ\r\nко\u{00AD}фе\r\n".utf8)
        let imported = try vocabulary.importText(sharedFixture)
        let repeated = try vocabulary.importText(sharedFixture)
        precondition(imported == 2 && repeated == 0 && vocabulary.terms == ["Café","две строки","ко\u{00AD}фе"])
        precondition(String(decoding:vocabulary.exportText(),as:UTF8.self) == "Café\nдве строки\nко\u{00AD}фе\n")
        precondition(String(decoding:vocabulary.exportText(selection:["ко\u{00AD}фе","Café"]),as:UTF8.self) == "Café\nко\u{00AD}фе\n")
        do {
            _ = try vocabulary.importText(Data("new\n<invalid>\n".utf8))
            preconditionFailure("Unexpectedly imported an invalid vocabulary")
        } catch let error as CocoaError {
            precondition(error.code == .fileReadCorruptFile)
        }
        let reopened = try Vocabulary(directory:folder)
        precondition(reopened.terms == ["Café","две строки","ко\u{00AD}фе"])
        try reopened.deleteAll(Set(reopened.terms))
        precondition(reopened.terms.isEmpty)
        print("PASS vocabulary UTF-8 transfer, merge and bulk delete")
    }
    for (band,hz) in [100.0,200,330,600,900,1600,2600,4200,7600].enumerated() {
        let signal = (0..<1024).map { Float(0.25*sin(2*Double.pi*hz*Double($0)/24000)) }
        let analyzer = Spectrum(rate:24000)
        var sample = VoiceLevels()
        signal.withUnsafeBufferPointer { analyzer.accept($0) { sample = $0 } }
        precondition(sample.volume > 0.4 && sample.bands.firstIndex(of:sample.bands.max()!) == band)
    }
    var quiet = CurrentFrame()
    quiet.state = .record
    var voice = quiet
    for i in 0..<30 {
        let now = Double(i)/30+1
        quiet.advance(dt:1.0/30,now:now,levels:VoiceLevels(),reduced:false)
        voice.advance(dt:1.0/30,now:now,levels:VoiceLevels(volume:0.8,bands:[1,1,1,0,0,0,0,0,0],measured:now),reduced:false)
    }
    var deformation = 0.0
    for i in 0..<72 {
        let angle = Double(i)*Double.pi/36
        let r = voice.radius(angle,0)
        precondition((0.78...1.22).contains(r))
        deformation = max(deformation,abs(r-quiet.radius(angle,0)))
    }
    precondition(deformation > 0.04)
    print("PASS nine frequency bands, live contour delta=\(deformation)")
    precondition(Editor.safeRange(CFRange(location:7,length:0),length:9,allowReplacement:false))
    precondition(!Editor.safeRange(CFRange(location:7,length:2),length:9,allowReplacement:false))
    precondition(Editor.safeRange(CFRange(location:7,length:2),length:9,allowReplacement:true))
    precondition(!Editor.safeRange(CFRange(location:7,length:3),length:9,allowReplacement:true))
    precondition(!Editor.safeRange(CFRange(location:-1,length:0),length:9,allowReplacement:true))
    let optionSpace = Hotkey(code: UInt32(kVK_Space), mods: UInt32(optionKey))
    precondition(!optionSpace.needsConfirmation && optionSpace.title == "⌥Space")
    precondition(Hotkey(code: UInt32(kVK_ANSI_D), mods: 0).needsConfirmation)
    precondition(Hotkey(code: UInt32(kVK_ANSI_D), mods: UInt32(shiftKey)).needsConfirmation)
    precondition(!Hotkey(code: UInt32(kVK_ANSI_D), mods: UInt32(shiftKey | controlKey)).needsConfirmation)
    precondition(Hotkey(code: UInt32(kVK_Escape), mods: 0).isPlainEscape)
    precondition(!Hotkey(code: UInt32(kVK_Escape), mods: UInt32(cmdKey)).isPlainEscape)
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let history = try History(location: tmp)
    let old = Entry(id: UUID(), date: Date(timeIntervalSince1970: 0), text: "old")
    try Data([1]).write(to: history.audio(old.id)); try history.save(old)
    for i in 1...100 { try history.save(Entry(id: UUID(), date: Date(timeIntervalSince1970: Double(i)), text: "synthetic")) }
    precondition(history.rows.count == 100)
    precondition(!FileManager.default.fileExists(atPath: history.audio(old.id).path))
    let restored = try History(location: tmp)
    precondition(restored.rows.count == 100 && restored.rows.first?.date.timeIntervalSince1970 == 100)
    let interrupted = Entry(id:UUID(),date:Date(),text:nil)
    try restored.begin(interrupted)
    try Data([2]).write(to:restored.audio(interrupted.id))
    let recovery = try History(location:tmp)
    precondition(recovery.rows.count == 101 && recovery.rows.first?.status == "interrupted")
    recovery.limit = 2
    try recovery.save(recovery.rows[1])
    precondition(recovery.rows.count == 101)
    try recovery.delete(interrupted.id)
    precondition(!FileManager.default.fileExists(atPath:recovery.audio(interrupted.id).path))
    try recovery.save(Entry(id:UUID(),date:Date(),text:"new"))
    precondition(recovery.rows.count == 2)
    let migrated = tmp.appendingPathComponent("legacy")
    try FileManager.default.createDirectory(at:migrated,withIntermediateDirectories:false)
    try JSONEncoder().encode([old]).write(to:migrated.appendingPathComponent("history.json"))
    let imported = try History(location:migrated)
    precondition(imported.rows.first?.text == "old")
    let suite = "migration."+UUID().uuidString
    let preferences = UserDefaults(suiteName:suite)!
    defer { preferences.removePersistentDomain(forName:suite) }
    let encoded = try JSONEncoder().encode(optionSpace)
    DictationApp.importPreferences(into:preferences,legacy:["shortcut":encoded,"inlineWord":true])
    precondition(preferences.data(forKey:"shortcut") == encoded && preferences.bool(forKey:"inlineWord"))
    preferences.removeObject(forKey:"shortcut")
    DictationApp.importPreferences(into:preferences,legacy:["shortcut":encoded])
    precondition(preferences.data(forKey:"shortcut") == nil)
    func fallbackAllowed(bundle:String = "example.notes",role:String = "AXTextField",subrole:String = "",
                         protected:Bool = false,composing:Bool = false,editable:Bool = true,
                         web:Bool = false,tag:String = "",attributes:[String:String] = [:]) -> Bool {
        PasteFallback.accepts(bundle:bundle,role:role,subrole:subrole,protected:protected,composing:composing,
                              editable:editable,inWebPage:web,tag:tag,attributes:attributes)
    }
    precondition(fallbackAllowed())
    precondition(fallbackAllowed(web:true,tag:"input",attributes:["autocomplete":"on","type":"search"]))
    precondition(!fallbackAllowed(bundle:"com.superlogical.rex",role:"AXTextArea"))
    precondition(!fallbackAllowed(subrole:"AXSecureTextField") && !fallbackAllowed(protected:true))
    precondition(!fallbackAllowed(editable:false) && !fallbackAllowed(composing:true))
    precondition(!fallbackAllowed(web:true))
    precondition(!fallbackAllowed(web:true,tag:"input",attributes:["type":"password"]))
    precondition(!fallbackAllowed(web:true,tag:"input",attributes:["autocomplete":"one-time-code"]))
    precondition(Editor.safeRexPaste("Rex: Юникод 🦜"))
    for rejected in [" ", "one\ntwo", "one\rtwo", "one\ttwo", "one\u{001b}[201~two",
                     "one\u{0085}two", "one\u{2028}two", "one\u{2029}two",
                     String(repeating:"x",count:32 * 1024 + 1)] {
        precondition(!Editor.safeRexPaste(rejected))
    }
    precondition(ChromeTextInsertion.genericAutocomplete("on",tag:"input",type:"search"))
    precondition(!ChromeTextInsertion.genericAutocomplete("one-time-code",tag:"input",type:"text"))
    precondition(!ChromeTextInsertion.genericAutocomplete("on",tag:"input",type:"password"))
    precondition(ChromeTextInsertion.customComposer(tag:"div",role:"AXTextArea",type:nil,ownEditableRoot:true,editable:true))
    precondition(!ChromeTextInsertion.customComposer(tag:"div",role:"AXTextArea",type:nil,ownEditableRoot:false,editable:true))
    for bundle in EditorPolicy.native + ["com.google.Chrome","com.superlogical.rex"] {
        precondition(!EditorPolicy.accepts(bundle:bundle,role:"AXTextArea",subrole:"",protected:true,composing:false,type:"textarea",identity:true))
        precondition(!EditorPolicy.accepts(bundle:bundle,role:"AXTextArea",subrole:"",protected:false,composing:true,type:"textarea",identity:true))
        precondition(!EditorPolicy.accepts(bundle:bundle,role:"AXTextArea",subrole:"",protected:false,composing:false,type:"textarea",identity:false))
    }
    print("Hotkey policy, durable history, recovery, deletion, migration, unsafe fields and FIFO: OK")
} else if CommandLine.arguments.dropFirst().first == "--download-vocabulary-model" {
    Task {
        do {
            _ = try await CtcModels.download()
            guard LocalSpeech.boostingReady else { throw CloudError.noModel }
            _ = try await CtcModels.loadDirect(from:LocalSpeech.boostDirectory)
            print("Parakeet CTC ready")
            exit(EXIT_SUCCESS)
        } catch { print("CTC download or validation failed"); exit(EXIT_FAILURE) }
    }
    dispatchMain()
} else if CommandLine.arguments.dropFirst().first == "--download-model" {
    Task {
        do { try await LocalSpeech.download(); print("Parakeet Ultra installed"); exit(EXIT_SUCCESS) }
        catch { print("Model setup failed: " + error.localizedDescription); exit(EXIT_FAILURE) }
    }
    dispatchMain()
} else if CommandLine.arguments.dropFirst().first == "--transcribe-fixture",
          CommandLine.arguments.count == 3 {
    let path = CommandLine.arguments[2]
    Task {
        do {
            print(try await LocalSpeech.shared.transcribe(URL(fileURLWithPath: path)))
            exit(EXIT_SUCCESS)
        } catch { print("Fixture recognition failed: " + error.localizedDescription); exit(EXIT_FAILURE) }
    }
    dispatchMain()
} else {
    let app = NSApplication.shared
    let delegate = DictationApp(check: try UICheck.fromArguments())
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    app.run()
}
