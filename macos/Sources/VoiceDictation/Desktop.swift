import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

extension DictationApp {
    static func importPreferences(into defaults: UserDefaults, legacy: [String:Any]) {
        guard !defaults.bool(forKey: "importedPrototype") else { return }
        for key in ["shortcut", "inlineWord"] where defaults.object(forKey: key) == nil {
            if let value = legacy[key] { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: "importedPrototype")
    }
    func installMenus() {
        let bar = NSMenu()
        func add(_ name: String, _ tag: Int = 0) -> NSMenu {
            let item = bar.addItem(withTitle: name, action: nil, keyEquivalent: "")
            item.tag = tag
            let menu = NSMenu(title: name)
            item.submenu = menu
            return menu
        }
        let app = add("Voice Dictation")
        app.addItem(withTitle:tr("О Voice Dictation","About Voice Dictation"), action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent:"")
        app.addItem(.separator())
        let preferences = item(tr("Настройки…","Settings…"), #selector(openPreferences))
        preferences.keyEquivalent = ","
        app.addItem(preferences)
        app.addItem(.separator())
        app.addItem(withTitle:tr("Скрыть Voice Dictation","Hide Voice Dictation"), action:#selector(NSApplication.hide(_:)), keyEquivalent:"h")
        app.addItem(withTitle:tr("Завершить Voice Dictation","Quit Voice Dictation"), action:#selector(NSApplication.terminate(_:)), keyEquivalent:"q")
        let file = add(tr("Файл","File"))
        let open = item(tr("Открыть Voice Dictation","Open Voice Dictation"),#selector(openMain))
        open.keyEquivalent = "0"
        file.addItem(open)
        file.addItem(withTitle:tr("Закрыть","Close"),action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = add(tr("Правка","Edit"))
        for (name, action, key) in [(tr("Отменить","Undo"),"undo:","z"),(tr("Повторить","Redo"),"redo:","Z"),(tr("Вырезать","Cut"),"cut:","x"),
                                     (tr("Копировать","Copy"),"copy:","c"),(tr("Вставить","Paste"),"paste:","v"),(tr("Выбрать всё","Select All"),"selectAll:","a")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        _ = add(tr("Диктовка","Dictation"),20)
        let windows = add(tr("Окно","Window"))
        windows.addItem(withTitle:tr("Свернуть","Minimize"),action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:tr("Масштаб","Zoom"),action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let dock = NSMenu()
        dock.autoenablesItems = false
        if let action = actions?.items.first?.copy() as? NSMenuItem { dock.addItem(action) }
        if active != nil { dock.addItem(item(tr("Отменить диктовку","Cancel dictation"), #selector(cancel))) }
        dock.addItem(item(tr("История","History"), #selector(openHistory)))
        dock.addItem(item(tr("Настройки…","Settings…"), #selector(openPreferences)))
        return dock
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMain()
        return true
    }
    @objc func openHistory() {
        showDetail(nil)
        pane = 1
        secondary = 1
        openMain()
    }
    @objc func openMain() {
        quick.hide()
        if home == nil {
            let window = ShortcutCaptureWindow(contentRect: NSRect(x:0,y:0,width:930,height:590),
                            styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
            window.captureKey = { [weak self] in self?.handleShortcutCapture($0) ?? false }
            window.cancelCapture = { [weak self] in self?.cancelShortcutCapture() }
            home = window
            home.title = "Voice Dictation"
            home.isReleasedWhenClosed = false
            NotificationCenter.default.addObserver(self,selector:#selector(clearCandidate),name:NSWindow.willCloseNotification,object:home)
            NotificationCenter.default.addObserver(self,selector:#selector(cancelShortcutCapture),name:NSWindow.willCloseNotification,object:home)
            NotificationCenter.default.addObserver(self,selector:#selector(cancelShortcutCapture),name:NSWindow.didResignKeyNotification,object:home)
            home.contentView = NSHostingView(rootView: Home(app:self))
            home.contentMinSize = NSSize(width:375,height:445)
            home.center()
            if check == nil { home.setFrameAutosaveName("VoiceDictationMain") }
        }
        if home.isKeyWindow && home.isVisible { return }
        if home.isMiniaturized { home.deminiaturize(nil) }
        home.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    @objc func openPreferences() {
        showDetail(.preferences)
        openMain()
    }
    @objc func statistics() {
        showDetail(.statistics)
        openMain()
    }
    @objc func clearCandidate() { candidate = "" }
    func finishIntro() {
        firstLaunch = false
        defaults.set(true, forKey:"introComplete")
        showDetail(nil)
    }
}

final class Vocabulary {
    let file: URL
    private(set) var terms: [String]
    init(directory: URL) throws {
        file = directory.appendingPathComponent("words.json")
        terms = FileManager.default.fileExists(atPath:file.path) ? try JSONDecoder().decode([String].self,from:Data(contentsOf:file)) : []
        try Self.validate(terms)
    }
    // Match Android: reject ISO controls and portable-format delimiters, not Unicode format characters.
    private static func portable(_ text: String) -> Bool {
        !text.unicodeScalars.contains {
            switch $0.value {
            case 0...31, 127...159, 0x2028, 0x2029, 0x3C, 0x3E: return true
            default: return false
            }
        }
    }
    private static let trimSpaces = CharacterSet(charactersIn:"\u{0020}\u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{202F}\u{205F}\u{3000}")
    static func validate(_ terms: [String]) throws {
        var seen = Set<String>()
        guard terms.reduce(0, { $0 + $1.utf8.count }) <= 65536 else { throw CocoaError(.fileWriteOutOfSpace) }
        for term in terms {
            guard !term.isEmpty, Self.portable(term),
                  seen.insert(term.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw CocoaError(.validationMissingMandatoryProperty) }
        }
    }
    func update(_ existing: String?, value: String?) throws {
        var list = terms
        if let existing { list.removeAll { $0 == existing } }
        if let value { list.insert(value.trimmingCharacters(in:.whitespacesAndNewlines),at:0) }
        try save(list)
    }
    func deleteAll(_ selected: Set<String>) throws {
        guard !selected.isEmpty else { return }
        guard selected.isSubset(of:Set(terms)) else { throw CocoaError(.fileNoSuchFile) }
        try save(terms.filter { !selected.contains($0) })
    }
    func mergeWords(_ incoming: [String]) throws -> Int {
        var keys = Set(terms.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        var additions: [String] = []
        for entry in incoming {
            guard Self.portable(entry) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let term = entry.trimmingCharacters(in:Self.trimSpaces)
            if !term.isEmpty && keys.insert(term.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                additions.append(term)
            }
        }
        if !additions.isEmpty { try save(terms + additions) }
        return additions.count
    }
    func importText(_ data: Data) throws -> Int {
        guard var text = String(data:data,encoding:.utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let entries = text.replacingOccurrences(of:"\r\n",with:"\n")
            .replacingOccurrences(of:"\r",with:"\n").components(separatedBy:"\n")
        return try mergeWords(entries)
    }
    func exportText(selection: Set<String>? = nil) -> Data {
        let words = selection.map { selected in terms.filter { selected.contains($0) } } ?? terms
        let text = words.isEmpty ? "" : words.joined(separator:"\n") + "\n"
        return Data(text.utf8)
    }
    private func save(_ list: [String]) throws {
        try Self.validate(list)
        try JSONEncoder().encode(list).write(to:file,options:.atomic)
        terms = list
    }
}

struct Home: View {
    @ObservedObject var app: DictationApp
    @Environment(\.colorScheme) var colors
    @State private var selectingWords = false
    @State private var selectedWords: Set<String> = []
    @State private var deletion: Set<String> = []
    @State private var confirmWordDeletion = false
    @State private var vocabularyTransferStatus = ""
    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 760
            HStack(spacing:0) {
                if wide {
                    dictation
                    Divider().allowsHitTesting(false)
                }
                VStack(spacing:0) {
                    if let detail = app.detail {
                        detailHeader(detail)
                        switch detail {
                        case .statistics: StatisticsView(app:app)
                        case .preferences: Preferences(app:app)
                        }
                    } else {
                        HStack(spacing:8) {
                            statisticsButton
                            Spacer(minLength:0)
                            Picker(tr("Раздел","Section"),selection:wide ? $app.secondary : $app.pane) {
                                if !wide { Text(tr("Диктовка","Dictation")).tag(0) }
                                Text(tr("История","History")).tag(1)
                                Text(tr("Словарь","Vocabulary")).tag(2)
                            }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:310)
                            Spacer(minLength:0)
                            preferencesButton
                        }.padding(16)
                        switch wide ? app.secondary : app.pane {
                        case 0: dictation
                        case 1: history
                        default: vocabulary
                        }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                 .frame(width:wide ? 380 : nil)
            }.onChange(of:wide ? app.secondary : app.pane) { _,section in if section != 1 { app.playback.stop() } }
        }.background(colors == .dark ? Color(red:28/255,green:25/255,blue:34/255) : Color(red:252/255,green:249/255,blue:1))
         .tint(colors == .dark ? Color(red:0.80,green:0.72,blue:0.95) : Color(red:120/255,green:86/255,blue:177/255))
         .sheet(isPresented:$app.showingInsertionHelp) { InsertionHelp(app:app) }
    }
    private var statisticsButton: some View {
        Button(action:app.statistics) { Image(systemName:"chart.bar") }
            .frame(width:36).help(tr("Статистика","Statistics")).accessibilityLabel(tr("Статистика","Statistics"))
    }
    private var preferencesButton: some View {
        Button(action:app.openPreferences) { Image(systemName:"gearshape") }
            .frame(width:36).help(tr("Настройки","Settings")).accessibilityLabel(tr("Настройки","Settings"))
    }
    private func detailHeader(_ detail: DictationApp.Detail) -> some View {
        ZStack {
            Button { app.showDetail(nil) } label: { Image(systemName:"chevron.backward") }
                .frame(width:36).keyboardShortcut("[",modifiers:.command)
                .help(tr("Назад","Back")).accessibilityLabel(tr("Назад","Back"))
                .frame(maxWidth:.infinity,alignment:.leading)
            Text(detail == .statistics ? tr("Статистика","Statistics") : tr("Настройки","Settings"))
                .font(.headline).accessibilityAddTraits(.isHeader)
        }.padding(16)
    }
    private var stopHint: String {
        if app.recordingWhileHeld { return tr("Отпусти для остановки","Release to finish") }
        if app.recordingByPress, let key = app.keys[.press]?.shortcut {
            return tr("Нажми \(key.title) ещё раз","Press \(key.title) again")
        }
        return tr("Нажми для остановки · правый клик для действий","Click to stop · Right-click for controls")
    }
    var dictation: some View {
        let busy = app.active != nil && app.recording == nil
        let progress = app.dot.phase == .check ? tr("Проверка…","Checking…") : (app.dot.phase == .edit ? tr("Обработка…","Editing…") : tr("Распознавание…","Transcribing…"))
        let title = busy ? progress : app.dot.phase == .copyReady ? tr("Скопировать текст","Copy text") :
            app.recording == nil ? tr("Начать диктовку","Start dictation") : tr("Остановить и распознать","Stop and transcribe")
        return VStack(spacing:12) {
            Spacer()
            Button(action:app.dictationButtonAction) {
                Brand(owner:app.dot)
                    .aspectRatio(1,contentMode:.fit).frame(maxWidth:312,maxHeight:312).contentShape(Circle())
            }.buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(.isButton)
                .contextMenu {
                    if app.active != nil { Button(tr("Отменить диктовку","Cancel dictation"),action:app.cancel) }
                    Button(tr("История","History"),action:app.openHistory)
                }
            if app.recording != nil {
                Text(stopHint).font(.callout).foregroundStyle(.secondary)
                Label(tr("Запись","Recording"),systemImage:"circle.fill").font(.title3.weight(.medium)).imageScale(.small)
                Text(String(format:"%02d:%02d",app.elapsedSeconds/60,app.elapsedSeconds%60)).font(.title.monospacedDigit())
            } else { Text(title).font(.title2.weight(.semibold)) }
            if app.active != nil {
                Button(tr("Отменить","Cancel"),action:app.cancel)
            } else {
                if app.keys.isEmpty {
                    Button(tr("Назначить горячие клавиши…","Set up shortcuts…"),action:app.openPreferences)
                } else {
                    VStack(spacing:6) {
                        ForEach(ShortcutMode.allCases,id:\.self) { mode in
                            if let key = app.keys[mode]?.shortcut {
                                Button(mode.title + "  " + key.title) { app.configureShortcut(mode) }
                                    .disabled(app.active != nil)
                            }
                        }
                    }
                }
                if app.insertionGuide == .perApp || !AXIsProcessTrusted() {
                    Button(app.insertionGuide.buttonTitle,action:app.showInsertionHelp)
                        .buttonStyle(.link).help(app.insertionGuide.path)
                        .accessibilityIdentifier("insertion-help-home")
                }
                Text(app.message.isEmpty ? (app.useCloud ? "OpenAI · gpt-transcribe" : tr("Parakeet Ultra  ·  На этом Mac","Parakeet Ultra  ·  On this Mac")) : app.message).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal)
            }
            Spacer()
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
         .foregroundStyle(colors == .dark ? Color(red:242/255,green:234/255,blue:251/255) : Color(red:48/255,green:41/255,blue:63/255))
         .background(colors == .dark ? Color(red:33/255,green:29/255,blue:43/255) : Color(red:245/255,green:241/255,blue:250/255))
    }
    @ViewBuilder var history: some View {
        if let history = app.history, !history.rows.isEmpty || app.unsaved != nil {
            ScrollView {
                if let row = app.unsaved {
                    Text(tr("Не удалось сохранить","Could not save")).foregroundStyle(.red)
                    if let text = row.result { Button(tr("Скопировать","Copy")) { app.copy(text) } }
                    Button(tr("Сохранить снова","Save again")) { app.persist(row) }
                }
                Text(tr("Сохранено · \(history.rows.count)","\(history.rows.count) saved")).font(.caption).foregroundStyle(.secondary)
                LazyVStack(spacing:12) {
                    ForEach(history.rows,id:\.id) { entry in
                        HistoryCard(app:app,entry:entry,url:history.audio(entry.id))
                            .id(entry.id)
                    }
                }.padding(.horizontal,16).padding(.bottom)
            }
        } else {
            ContentUnavailableView(tr("Здесь появятся записи","Recordings appear here"),systemImage:"waveform",description:Text(tr("Аудио и текст сохраняются на этом Mac.","Audio and text are stored on this Mac.")))
        }
    }
    func update(_ old: String?, _ value: String?) {
        guard let dictionary = app.dictionary else { app.problem = tr("Словарь недоступен","Vocabulary unavailable"); return }
        do {
            try dictionary.update(old,value:value)
            app.words = dictionary.terms
            app.draft = ""; app.editing = nil; app.problem = ""
        } catch { app.problem = tr("Проверь слово, дубликаты и лимит 64 КБ.","Check the term, duplicates and the 64 KB limit.") }
    }
    private func endWordSelection() {
        selectingWords = false
        selectedWords.removeAll()
    }
    private func deleteSelectedWords() {
        guard let dictionary = app.dictionary else { return }
        do {
            try dictionary.deleteAll(deletion)
            app.words = dictionary.terms
            if let word = app.editing, deletion.contains(word) {
                app.editing = nil
                app.draft = ""
            }
            app.problem = ""
            endWordSelection()
        } catch {
            app.problem = tr("Не удалось удалить выбранные слова.","Couldn't delete the selected words.")
        }
    }
    private func importVocabulary() {
        guard let dictionary = app.dictionary else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .utf8PlainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        app.problem = ""
        vocabularyTransferStatus = ""
        do {
            let handle = try FileHandle(forReadingFrom:url)
            defer { try? handle.close() }
            let maxBytes = 512 * 1024
            var data = Data()
            while let chunk = try handle.read(upToCount:8192), !chunk.isEmpty {
                guard data.count + chunk.count <= maxBytes else { throw CocoaError(.fileReadTooLarge) }
                data.append(chunk)
            }
            let added = try dictionary.importText(data)
            app.words = dictionary.terms
            vocabularyTransferStatus = tr("Добавлено слов: ","Words added: ") + String(added)
        } catch {
            app.problem = tr("Не удалось импортировать слова. Проверьте файл UTF-8 и лимит словаря.","Couldn't import words. Check the UTF-8 text file and the vocabulary limit.")
        }
    }
    private func exportVocabulary(selection: Set<String>?) {
        guard let dictionary = app.dictionary, selection?.isEmpty != true else { return }
        let data = dictionary.exportText(selection:selection)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "voice-dictation-words.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        app.problem = ""
        vocabularyTransferStatus = ""
        do {
            try data.write(to:url,options:.atomic)
            vocabularyTransferStatus = tr("Словарь экспортирован","Vocabulary exported")
        } catch { app.problem = tr("Не удалось сохранить файл словаря.","Couldn't save the vocabulary file.") }
    }
    var vocabulary: some View {
        let selection = selectedWords.intersection(app.words)
        return VStack {
            if selectingWords {
                Text("\(selection.count) " + tr("выбрано","selected"))
                HStack {
                    Button(tr("Выбрать все","Select all")) { selectedWords = Set(app.words) }
                        .disabled(selection.count == app.words.count)
                    Button(tr("Удалить выбранные","Delete selected"),role:.destructive) {
                        deletion = selection
                        confirmWordDeletion = true
                    }.disabled(selection.isEmpty || app.dictionary == nil)
                    Button(tr("Отмена","Cancel")) { endWordSelection() }
                }
            } else {
                HStack {
                    TextField(tr("Слово или фраза","Word or phrase"),text:$app.draft).onSubmit { update(app.editing,app.draft) }
                    if app.editing != nil { Button(tr("Отмена","Cancel")) { app.draft = ""; app.editing = nil } }
                    Button(app.editing == nil ? tr("Добавить","Add") : tr("Сохранить","Save")) { update(app.editing,app.draft) }.disabled(app.draft.isEmpty)
                    Button(tr("Выбрать","Select")) { app.problem = ""; selectingWords = true }
                        .disabled(app.words.isEmpty || app.dictionary == nil)
                }
            }
            if !app.problem.isEmpty { Text(app.problem).foregroundStyle(.red) }
            Text(LocalSpeech.boostingReady ? tr("Подсказки для OpenAI и Parakeet","Hints for OpenAI and Parakeet") : tr("Для подсказок на Mac скачай модель словаря в настройках.","Download the vocabulary model in Settings for on-device hints.")).font(.caption).foregroundStyle(.secondary)
            List(app.words,id:\.self) { word in
                if selectingWords {
                    Toggle(word,isOn:Binding(get:{selectedWords.contains(word)},set:{ checked in
                        if checked { selectedWords.insert(word) } else { selectedWords.remove(word) }
                    })).toggleStyle(.checkbox)
                } else { HStack {
                    Text(word)
                    Spacer()
                    Menu {
                        Button(tr("Изменить","Change")) { app.draft = word; app.editing = word }
                        Button(tr("Удалить","Delete"),role:.destructive) { update(word,nil) }
                    } label: { Image(systemName:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(tr("Действия со словом","Word actions"))
                } }
            }.scrollContentBackground(.hidden)
            HStack(spacing:8) {
                if !vocabularyTransferStatus.isEmpty && app.problem.isEmpty {
                    Text(vocabularyTransferStatus).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !selectingWords {
                    Button(action:importVocabulary) { Image(systemName:"square.and.arrow.down") }
                        .help(tr("Импортировать слова","Import words"))
                        .accessibilityLabel(tr("Импортировать слова","Import words"))
                }
                let exportLabel = selectingWords
                    ? tr("Экспортировать выбранные слова","Export selected words") : tr("Экспортировать слова","Export words")
                Button { exportVocabulary(selection:selectingWords ? selection : nil) } label: {
                    Image(systemName:"square.and.arrow.up")
                }
                .help(exportLabel)
                .accessibilityLabel(exportLabel)
                .disabled(selectingWords && selection.isEmpty)
            }.disabled(app.dictionary == nil).padding(.bottom,10)
        }.padding(.horizontal,16)
            .alert(tr("Удалить выбранные слова?","Delete selected words?"),isPresented:$confirmWordDeletion) {
                Button(tr("Отмена","Cancel"),role:.cancel) {}
                Button(tr("Удалить","Delete"),role:.destructive) { deleteSelectedWords() }
            } message: {
                Text("\(deletion.count) " + tr("из словаря будет удалено.","selected entries will be removed from the vocabulary."))
            }
    }
}

// A non-interactive background lets the main window cancel capture when the
// user clicks elsewhere, even if another Settings field receives focus.
private struct ShortcutCaptureBounds: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            (window as? ShortcutCaptureWindow)?.captureRow = self
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}

struct Preferences: View {
    static let appVersion = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String

    private var swapTitle: String {
        if app.keys.count == 2 { return tr("Поменять сочетания местами","Swap shortcuts") }
        return app.keys[.hold] == nil
            ? tr("Переключить на удержание","Switch to hold")
            : tr("Переключить на нажатие","Switch to toggle")
    }
    @ObservedObject var app: DictationApp

    private func shortcutRow(_ mode: ShortcutMode) -> some View {
        let capture = app.shortcutCapture.flatMap { $0.mode == mode ? $0 : nil }
        return VStack(alignment:.leading, spacing:6) {
            LabeledContent(mode.title) {
                HStack(spacing:6) {
                    if let capture {
                        Button(capture.pending?.title ?? tr("Нажми сочетание…","Press shortcut…")) {
                            app.configureShortcut(mode)
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("shortcut-capture-\(mode.storageKey)")
                        Button(action:app.saveShortcutCapture) { Image(systemName:"checkmark") }
                            .disabled(capture.pending == nil)
                            .help(tr("Сохранить сочетание","Save shortcut"))
                            .accessibilityLabel(tr("Сохранить сочетание","Save shortcut"))
                        Button(action:app.cancelShortcutCapture) { Image(systemName:"xmark") }
                            .help(tr("Отменить изменение","Cancel change"))
                            .accessibilityLabel(tr("Отменить изменение","Cancel change"))
                    } else {
                        Button(app.keys[mode]?.shortcut.title ?? tr("Назначить…","Assign…")) {
                            app.configureShortcut(mode)
                        }
                        .accessibilityIdentifier("shortcut-edit-\(mode.storageKey)")
                        if app.keys[mode] != nil {
                            Button { app.clearShortcut(mode) } label: { Image(systemName:"xmark.circle") }
                                .help(tr("Отключить сочетание","Remove shortcut"))
                                .accessibilityLabel(tr("Отключить сочетание","Remove shortcut"))
                                .disabled(app.shortcutCapture != nil)
                        }
                    }
                }.buttonStyle(.bordered)
            }
            if let capture {
                if let warning = capture.warning {
                    Text(warning).font(.caption).foregroundStyle(.secondary)
                }
                if let error = capture.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }.background {
            if capture != nil { ShortcutCaptureBounds() }
        }
    }

    var body: some View {
        VStack {
            Form {
                if app.firstLaunch {
                    Text(tr("Добро пожаловать в Voice Dictation","Welcome to Voice Dictation")).font(.headline)
                    insertionAccess
                }
                Section(tr("Строка меню","Menu bar")) {
                    Toggle(tr("Показывать Voice Dictation в строке меню","Show Voice Dictation in the menu bar"),
                           isOn:Binding(get:{app.quick.enabled},set:app.quick.setEnabled))
                        .accessibilityIdentifier("show-quick-panel")
                }
                Section(tr("Горячие клавиши","Keyboard shortcuts")) {
                    ForEach(ShortcutMode.allCases,id:\.self) { mode in
                        shortcutRow(mode)
                    }
                    if !app.keys.isEmpty {
                        Button(swapTitle,action:app.swapShortcuts)
                            .disabled(app.shortcutCapture != nil)
                    }
                    Text(tr("Удерживай первое сочетание, пока говоришь. Второе нажми один раз для начала и ещё раз для остановки.",
                            "Hold the first shortcut while speaking. Press the second once to start and again to stop."))
                        .foregroundStyle(.secondary)
                }.disabled(app.active != nil)
                if !app.firstLaunch { insertionAccess }
                CloudPreferences(app:app)
                Section(tr("Диктовка","Dictation")) {
                    Toggle(tr("Закрепить панель диктовки","Keep the dictation panel visible"),isOn:Binding(get:{app.dot.pinned},set:app.pin))
                    Button(tr("Вернуть панель вниз по центру","Reset panel to bottom center")) {
                        app.defaults.removeObject(forKey:"panelX")
                        app.defaults.removeObject(forKey:"panelY")
                        app.dot.position()
                    }
                    LabeledContent(tr("Микрофон","Microphone")) {
                        Button(AVCaptureDevice.authorizationStatus(for:.audio) == .authorized ? tr("Разрешено","Allowed") : tr("Настроить…","Set up…")) {
                            guard app.check == nil else { return }
                            if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
                                AVCaptureDevice.requestAccess(for:.audio) { _ in DispatchQueue.main.async { app.objectWillChange.send() } }
                            } else if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    LabeledContent("Parakeet Ultra") {
                        Button(LocalSpeech.installed ? tr("Установлена","Installed") : tr("Скачать…","Download…"),action:app.downloadModel).disabled(LocalSpeech.installed || app.active != nil)
                    }
                }
                ProcessingPreferences(app:app)
                Section(tr("Приложение","Application")) {
                    if let version = Self.appVersion, !version.isEmpty {
                        LabeledContent(tr("Версия","Version"),value:version)
                    }
                    Picker(tr("Язык после перезапуска","Language after restart"),selection:Binding(get:{app.defaults.string(forKey:"language") ?? (Language.russian ? "ru":"en")},set:{
                        app.defaults.set($0,forKey:"language")
                        app.objectWillChange.send()
                    })) { Text("Русский").tag("ru"); Text("English").tag("en") }
                    Button(tr("Сохранить диагностику ZIP…","Save diagnostics ZIP…"),action:app.exportDiagnostics)
                    Text(tr("Только коды событий и время. Без аудио, текста и ключа.","Only event codes and times. No audio, text or key.")).foregroundStyle(.secondary)
                }
                Section(tr("Вставка в редакторы","Editor insertion")) {
                    Picker(tr("Способ вставки","Insertion method"),selection:Binding(
                        get:{app.insertionMode},set:{app.insertionMode = $0})) {
                        ForEach(InsertionMode.allCases,id:\.self) { mode in Text(mode.title).tag(mode) }
                    }.disabled(app.active != nil || app.requestingMic).accessibilityIdentifier("insertion-method")
                    if app.insertionMode != .direct {
                        Text(app.insertionMode == .automatic
                            ? tr("В ChatGPT, Codex, Chrome и Rex используется ⌘V. В других редакторах приложение сначала пробует прямую вставку.","Uses ⌘V in ChatGPT, Codex, Chrome and Rex. Tries direct insertion first in other editors.")
                            : tr("В поддерживаемых редакторах используется ⌘V.","Uses ⌘V in supported editors."))
                        Text(tr("После ⌘V буфер восстанавливается. Текст может попасть в историю буфера или синхронизацию.","The clipboard is restored after ⌘V. Clipboard managers or sync may retain text.")).foregroundStyle(.secondary)
                    }
                    Button(app.insertionGuide.buttonTitle,action:app.showInsertionHelp).help(app.insertionGuide.path)
                    Toggle(tr("Заменять выделенный текст диктовкой","Replace selected text with dictation"),isOn:Binding(
                        get:{app.defaults.bool(forKey:"replaceSelection")},set:{
                            app.defaults.set($0,forKey:"replaceSelection")
                            app.objectWillChange.send()
                        })).disabled(app.active != nil)
                    Text(tr("Вставка возможна только в исходное поле, пока курсор или выделение остаются на месте.","Insertion requires the original field and an unchanged cursor or selection.")).foregroundStyle(.secondary)
                    Toggle(tr("Текст рядом с курсором","Text near the cursor"),isOn:Binding(get:{app.defaults.bool(forKey:"context")},set:{
                        app.defaults.set($0,forKey:"context")
                        app.dot.refreshPreview()
                        app.objectWillChange.send()
                    }))
                    Text(tr("Скобки на закреплённой панели показывают, что рядом с курсором есть текст. В покое проверка идёт на Mac. При явной остановке диктовки OpenAI получит до 160 единиц UTF-16 слева и 80 справа от курсора. Фрагмент не сохраняется.","Brackets on the pinned panel indicate available text. The idle check runs on this Mac. On explicit stop, send OpenAI up to 160 UTF-16 units before and 80 after the original cursor. This excerpt is never saved.")).foregroundStyle(.secondary)
                    Toggle(tr("Одно слово внутри текста — со строчной и без точки","Lowercase a single word inside text and drop its period"),isOn:Binding(get:{app.defaults.bool(forKey:"inlineWord")},set:{_ in app.toggleWord()}))
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            if app.firstLaunch {
                HStack {
                    Button(tr("Пропустить","Skip"),action:app.finishIntro)
                    Spacer()
                    Button(tr("Готово","Done"),action:app.finishIntro).keyboardShortcut(.defaultAction)
                }.padding()
            }
        }
    }

    private var insertionAccess: some View {
        Section(tr("Автовставка","Automatic insertion")) {
            Text(app.insertionGuide.path).fixedSize(horizontal:false,vertical:true)
            Button(app.insertionGuide.buttonTitle,action:app.showInsertionHelp)
                .help(app.insertionGuide.path).accessibilityIdentifier("insertion-help-settings")
            Text(tr("Без доступа текст можно скопировать из истории.","You can always copy text from History without this access."))
                .foregroundStyle(.secondary)
        }
    }
}
