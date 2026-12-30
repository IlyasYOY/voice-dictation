import AppKit
import AVFoundation
import Carbon

private extension DictationApp {
    var holdID: UInt32 { keys[.hold]?.id ?? 0 }
}

// Never request permissions. Only the explicit chrome phase posts a global
// shortcut and uses temporary pasteboard contents in a new browser profile.
final class UICheck {
    let fixtures: URL
    let output: URL
    let defaults: UserDefaults
    let suite: String
    let pasteboard = NSPasteboard.withUniqueName()
    var historyProbe: HistoryProbe?
    var storage: URL { output.appendingPathComponent("history") }
    var transport: Cloud.Transport?
    var sample = "en"
    var denied = false
    var insertionGuide: InsertionGuide?
    var openedGuide: InsertionGuide?
    var insertion: (() -> Insertion?)?
    var previewSample: (() -> Bool)?
    var previewFixture: (() -> Bool)?
    private let restart: Bool
    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    static func fromArguments() throws -> UICheck? {
        let args = CommandLine.arguments
        guard args.contains("--exercise-ui") else { return nil }
        guard args.count == 6, args[1] == "--exercise-ui", let id = UUID(uuidString: args[4]),
              ["start", "restart", "textedit", "desktop", "desktop-toggle", "motion", "quick", "quick-restart", "chrome", "shortcuts", "insertion-help", "migration", "asr", "asr-tiny", "asr-parakeet"].contains(args[5]) else { throw Failure("Invalid check parameters") }
        return try UICheck(fixtures: URL(fileURLWithPath: args[2]), output: URL(fileURLWithPath: args[3]),
                           id: id, restart: ["restart","quick-restart","migration"].contains(args[5]))
    }
    init(fixtures: URL, output: URL, id: UUID, restart: Bool) throws {
        self.fixtures = fixtures
        self.output = output.appendingPathComponent(id.uuidString)
        self.restart = restart
        suite = "io.github.ilyasyoy.voicedictation.check." + id.uuidString
        guard let isolated = UserDefaults(suiteName: suite) else { throw Failure("No isolated defaults") }
        defaults = isolated
        if !restart {
            try FileManager.default.createDirectory(at: self.output, withIntermediateDirectories: false)
        } else if !FileManager.default.fileExists(atPath: self.output.path) { throw Failure("Missing check") }
    }
    static func checkInsertionGuide() {
        for (major, minor, expected) in [(14,0,InsertionGuide.accessibility), (27,2,.accessibility), (27,3,.perApp), (28,0,.perApp)] {
            let version = OperatingSystemVersion(majorVersion:major,minorVersion:minor,patchVersion:1)
            precondition(InsertionGuide.forVersion(version) == expected)
        }
        let previous = Language.russian
        defer { Language.russian = previous }
        for russian in [true,false] {
            Language.russian = russian
            precondition(InsertionGuide.accessibility.path.hasSuffix(tr("Универсальный доступ","Accessibility")))
            precondition(InsertionGuide.perApp.path.hasSuffix(tr("Обход защиты системы и приложений","System & App Protection Override")))
            precondition(InsertionGuide.perApp.steps.last?.contains("Choose Apps") == true)
        }
        print("PASS insertion help before and since macOS 27.3, RU and EN")
    }

    @MainActor static func checkEditSettings() throws {
        let tmp = FileManager.default.temporaryDirectory
        let check = try UICheck(fixtures:tmp,output:tmp,id:UUID(),restart:false)
        defer {
            check.pasteboard.releaseGlobally()
            check.defaults.removePersistentDomain(forName:check.suite)
            try? FileManager.default.removeItem(at:check.output)
        }
        for invalid in ["", "/file", "foo/../file", "a//file", ".cache", "%2e%2e", "a\\b"] {
            precondition(!SpeechPackage.Asset.safe(invalid))
        }
        let store = SpeechStore(root: check.output, legacy: false)
        let other = check.output.appendingPathComponent("untouched")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: store.managed(.tiny), withDestinationURL: other)
        precondition(!store.safe(store.managed(.tiny)))
        precondition((try? store.remove(.tiny)) == nil && FileManager.default.fileExists(atPath: other.path))
        for package in [SpeechPackage.parakeet, .vocabulary] {
            let folder = other.appendingPathComponent(package.rawValue)
            for asset in package.assets {
                let path = folder.appendingPathComponent(asset.path)
                try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([1]).write(to: path)
            }
            precondition(store.usableShared(package, at: folder))
            let weight = package.assets.first { $0.path.hasSuffix("/weights/weight.bin") }!
            try FileManager.default.removeItem(at: folder.appendingPathComponent(weight.path))
            precondition(!store.usableShared(package, at: folder))
        }
        let sample = other.appendingPathComponent("file")
        try Data("abc".utf8).write(to: sample)
        try SpeechStore.validate(sample, count: 3, sha: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        precondition((try? SpeechStore.validate(sample, count: 3, sha: "bad")) == nil)
        let legacy = #"{"model":"gpt-6-luna","enabled":false,"fast":true,"decide":true,"prompt":"Original"}"#
        check.defaults.set(Data(legacy.utf8),forKey:"editing")
        check.defaults.set(true,forKey:"hasKey")
        let app = DictationApp(check:check)
        precondition(app.localModel == .parakeet && app.useCustomWords && app.hasKey)
        app.defaults.set(SpeechPackage.tiny.rawValue, forKey: "speechModel")
        app.wordsBinding.wrappedValue = false
        let restoredApp = DictationApp(check: check)
        precondition(restoredApp.localModel == .tiny && !restoredApp.useCustomWords && restoredApp.hasKey)
        app.editOptions = app.savedEdit
        let cloud = Cloud(key:"fixture",allowed:{ false })
        func payload() throws -> Cloud.JSON { try cloud.editPayload("Synthetic",settings:app.savedEdit) }
        let initial = try payload()
        precondition(initial["reasoning"] == nil && initial["service_tier"] as? String == "fast")
        app.editOptions.prompt = "Draft"
        let effort = app.editBinding(\.reasoningEffort)
        let model = app.editBinding(\.model)
        effort.wrappedValue = ReasoningEffort.none
        let luna = try payload()
        precondition(luna["reasoning"] as? [String:String] == ["effort":"none"] && luna["service_tier"] as? String == "fast")
        model.wrappedValue = "gpt-6-astra"
        precondition(effort.wrappedValue == nil && !app.editOptions.reasoningLevels.contains(.none))
        effort.wrappedValue = .high
        let astra = try payload()
        precondition(astra["reasoning"] as? [String:String] == ["effort":"high"] && astra["service_tier"] == nil)
        model.wrappedValue = "gpt-4.1-mini"
        let legacyModel = try payload()
        precondition(app.editOptions.reasoningLevels.isEmpty && legacyModel["reasoning"] == nil)
        model.wrappedValue = "gpt-6-luna"
        precondition(effort.wrappedValue == ReasoningEffort.none)
        effort.wrappedValue = nil
        let reset = try payload()
        precondition(reset["reasoning"] == nil && !app.savedEdit.enabled && app.savedEdit.decide)
        model.wrappedValue = "gpt-6-astra"
        precondition(app.savedEdit.reasoningEffort == .high && app.savedEdit.prompt == "Original" && app.editOptions.prompt == "Draft")
        let invalid = #"{"model":"gpt-6.1-sol","enabled":true,"fast":false,"decide":false,"prompt":"Keep","reasoningByModel":{"gpt-6.1-sol":"none","gpt-6-sol":"future"}}"#
        check.defaults.set(Data(invalid.utf8),forKey:"editing")
        var restored = app.savedEdit
        precondition(restored.reasoningEffort == nil && restored.prompt == "Keep")
        restored.model = "gpt-6-sol"
        precondition(restored.reasoningEffort == nil)
        print("PASS editing preferences, per-model reasoning, defaults, Fast and draft isolation")
    }

    func record(to file: URL) throws -> Recording {
        let source = fixtures.appendingPathComponent(sample + ".m4a")
        let audio = try AVAudioFile(forReading: source)
        let format = audio.processingFormat
        guard audio.length > 0, Double(audio.length) / format.sampleRate < 60,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 0.12))
        else { throw Failure("Invalid sample") }
        let rate = 24000.0
        guard let mono = AVAudioFormat(standardFormatWithSampleRate:rate,channels:1),
              let converter = AVAudioConverter(from:format,to:mono),
              let converted = AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:8192) else { throw Failure("Converter") }
        let spectrum = Spectrum(rate:rate)
        var levels: [VoiceLevels] = []
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            var consumed = false
            var error:NSError?
            let status = converter.convert(to:converted,error:&error) { _, flag in
                guard !consumed else { flag.pointee = .noDataNow; return nil }
                consumed = true
                flag.pointee = .haveData
                return buffer
            }
            guard status != .error, error == nil, let data = converted.floatChannelData?[0] else { throw Failure("Convert sample") }
            let frames = UnsafeBufferPointer(start: data, count: Int(converted.frameLength))
            spectrum.accept(frames) { levels.append($0) }
        }
        guard !levels.isEmpty else { throw Failure("Empty sample") }
        try FileManager.default.copyItem(at: source, to: file)
        if CommandLine.arguments.last == "motion" {
            // Model a tap delivering several analysis windows together every 100 ms.
            let batches = stride(from:0.0,to:Double(levels.count),by:2400.0/1024).map { levels[Int($0)] }
            return .sample(batches,ProcessInfo.processInfo.systemUptime,0.1)
        }
        return .sample(levels,ProcessInfo.processInfo.systemUptime,1024/rate)
    }

    private func require(_ ok: Bool, _ why: String) throws {
        if !ok { throw Failure(why) }
    }
    @MainActor private func capture(_ window: NSWindow, _ name: String) throws {
        guard window.isVisible, let view = window.contentView else { throw Failure("Hidden " + name) }
        try captureView(view,name)
    }
    @MainActor private func captureView(_ view:NSView,_ name:String) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("Bitmap") }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let png = image.converting(to:.sRGB, renderingIntent:.relativeColorimetric)?.representation(using: .png, properties: [:]) else { throw Failure("PNG") }
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }

    // Only send Carbon events inside this application, after OS registration.
    private func key(_ id: UInt32, down: Bool) throws {
        var event: EventRef?
        var key = EventHotKeyID(signature: 0x4B4C594B, id: id)
        let kind = down ? kEventHotKeyPressed : kEventHotKeyReleased
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(), 0, &event) == noErr,
              let event else { throw Failure("Create Carbon event") }
        defer { ReleaseEvent(event) }
        try require(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                      MemoryLayout<EventHotKeyID>.size, &key) == noErr, "Set key")
        try require(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr, "Dispatch key")
    }
    @MainActor private func changeKey(_ id: UInt32, down: Bool) async throws {
        try key(id, down:down)
        await Task.yield()
        try await Task.sleep(for:.milliseconds(25))
    }
    @MainActor private func press(_ id: UInt32) async throws {
        try await changeKey(id,down:true)
        try await changeKey(id,down:false)
    }
    @MainActor private func hold(_ app:DictationApp) async throws {
        try await changeKey(app.holdID,down:true)
        guard let id = app.active?.id,app.recordingWhileHeld else { throw Failure("Key down must record") }
        try await changeKey(app.holdID,down:true)
        try require(app.active?.id == id && app.recordingWhileHeld && app.task == nil,"Ignore repeats")
    }
    @MainActor private func release(_ app:DictationApp) async throws {
        try await changeKey(app.holdID,down:false)
        try require(!app.recordingWhileHeld && app.recording == nil,"Release ends recording")
    }
    @MainActor private func menu(_ app: DictationApp, _ title: String) throws {
        guard let menu = app.actions, let item = menu.item(withTitle: title), item.isEnabled
        else { throw Failure("Menu: " + title) }
        menu.performActionForItem(at: menu.index(of: item))
    }
    @MainActor private func configure(_ window: NSWindow, _ code: Int, _ name: String,
                                      _ flags: NSEvent.ModifierFlags = [.command, .option, .control]) throws {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: name, charactersIgnoringModifiers: name, isARepeat: false,
            keyCode: UInt16(code)) else { throw Failure("Create key") }
        NSApp.sendEvent(event)
    }
    @MainActor private func waitForResult(_ app: DictationApp, since start: TimeInterval) async throws -> String {
        while app.active != nil && ProcessInfo.processInfo.systemUptime - start < 35 {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard app.active == nil, let text = app.history?.rows.first?.text else {
            throw Failure("No result: " + app.dot.status)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("sample=\(sample) stop-to-result-ms=\(Int(elapsed * 1000)) text=\(text)")
        return text
    }
    @MainActor func run(_ app: DictationApp) async {
        do {
            try await Task.sleep(for: .milliseconds(450))
            print("AX=\(AXIsProcessTrusted()) post=\(CGPreflightPostEventAccess()) local=\(LocalSpeech.installed)")
            guard let history = app.history else { throw Failure("History") }
            if CommandLine.arguments.last?.hasPrefix("asr") == true {
                defer { defaults.removePersistentDomain(forName: suite) }
                try await exerciseASR(app, history)
                print("PASS local ASR")
            } else if CommandLine.arguments.last == "migration" {
                defer { defaults.removePersistentDomain(forName: suite) }
                guard let row = history.rows.first else { throw Failure("Missing synthetic history") }
                try require(history.limit == 137 && app.offline && app.localModel == .parakeet && app.useCustomWords,
                            "Legacy settings and local defaults")
                try require(app.words == ["VectorNotes"] && row.text == "Synthetic note" && row.manual == "Edited note"
                            && row.source == "Parakeet Ultra" && FileManager.default.fileExists(atPath: history.audio(row.id).path),
                            "Retained words, text, edit and recording")
                app.openPreferences()
                try await screenshot(app, "upgrade")
                print("PASS legacy offline, vocabulary, history limit, transcript, edit and audio")
            } else if CommandLine.arguments.last == "insertion-help" {
                defer { defaults.removePersistentDomain(forName:suite) }
                try await exerciseInsertionHelp(app)
                print("PASS insertion help UI")
            } else if CommandLine.arguments.last == "shortcuts" {
                defer { defaults.removePersistentDomain(forName:suite) }
                try await exerciseInlineShortcuts(app)
                print("PASS inline shortcuts")
            } else if CommandLine.arguments.last == "chrome" {
                defer {defaults.removePersistentDomain(forName:suite)}
                try await exerciseChrome(app)
                print("PASS Chrome")
            } else if CommandLine.arguments.last == "quick" {
                try await exerciseQuick(app)
                print("PASS quick")
            } else if CommandLine.arguments.last == "quick-restart" {
                defer { defaults.removePersistentDomain(forName:suite) }
                try require(app.quick.enabled && app.quick.item != nil && app.quick.panel == nil,"Menu item restore")
                try require(app.offline && app.hasKey && app.dot.pinned && app.editOptions.enabled &&
                    app.editOptions.decide && app.editOptions.fast && app.editOptions.prompt == EditSettings().prompt,"Quick preferences restore")
                app.quick.item?.button?.performClick(nil)
                try require(app.quick.panel?.isVisible == true && app.quick.section == .statistics,"Reopen statistics after restart")
                try await Task.sleep(for:.milliseconds(300))
                if let panel = app.quick.panel { try capture(panel,"quick-restart") }
                app.quick.setEnabled(false)
                try require(!app.quick.enabled && app.quick.panel == nil && app.quick.item == nil,"Immediate removal")
                print("PASS quick restart")
            } else if CommandLine.arguments.last == "motion" {
                defer { defaults.removePersistentDomain(forName:suite) }
                try await exerciseMotion(app)
                print("PASS motion")
            } else if CommandLine.arguments.last == "desktop" || CommandLine.arguments.last == "desktop-toggle" {
                let mode: ShortcutMode = CommandLine.arguments.last == "desktop-toggle" ? .press : .hold
                defer { defaults.removePersistentDomain(forName:suite) }
                app.finishIntro()
                app.home.makeKeyAndOrderFront(nil)
                sample = "word"
                let key = Hotkey(code:UInt32(kVK_ANSI_J),mods:UInt32(controlKey | optionKey | shiftKey | cmdKey))
                try require(app.register(key,mode:mode) == noErr,"Register external test key")
                func signal(_ name:String) throws {
                    try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to:output.appendingPathComponent(name))
                }
                func wait(_ ready:()->Bool) async throws {
                    for _ in 0..<200 {
                        if ready() { return }
                        try await Task.sleep(for:.milliseconds(100))
                    }
                    throw Failure("External UI timeout")
                }
                try signal("ready")
                try await wait { app.recording != nil }
                try signal("recording")
                if mode == .press {
                    try await Task.sleep(for:.milliseconds(500))
                    try require(app.recordingByPress,"Toggle must survive release")
                    try signal("latched")
                }
                try await wait { app.active == nil }
                try require(history.rows.first?.text == "Молоко.","OS hotkey to Parakeet")
                print("PASS system shortcut")
                app.home.performClose(nil)
                try signal("closed")
                try await wait { app.home.isVisible }
                try require(app.keys[mode] != nil,"hotkey after Dock reopen")
                print("PASS Dock reopen")
                try signal("reopened")
            } else if CommandLine.arguments.last == "textedit" {
                defer { defaults.removePersistentDomain(forName: suite) }
                app.finishIntro()
                app.cancelShortcutCapture()
                try await exerciseTextEdit(app)
                print("PASS TextEdit")
            } else if restart {
                try require(app.keys[.hold] != nil && app.keys[.hold]?.shortcut.code == UInt32(kVK_ANSI_J)
                            && app.shortcutCapture == nil, "Shortcut restore")
                try require(history.rows.contains { $0.text?.hasPrefix("A rainbow") == true }
                            && history.rows.allSatisfy { FileManager.default.fileExists(atPath: history.audio($0.id).path) },
                            "History restore")
                try require(app.keys[.press]?.shortcut.code == UInt32(kVK_ANSI_K),"Toggle restore")
                app.configurePress()
                app.cancelShortcutCapture()
                app.clearShortcut(.press)
                try require(app.keys[.press] == nil && app.keys[.hold] != nil && defaults.data(forKey:"pressShortcut") == nil,"Disable toggle only")
                app.configure()
                app.cancelShortcutCapture()
                app.clearShortcut(.hold)
                try require(app.keys[.hold] == nil && defaults.data(forKey: "shortcut") == nil, "Disable")
                defaults.removePersistentDomain(forName: suite)
                print("PASS restart rows=\(history.rows.count), hotkey restore and disable")
            } else {
                try exercisePasteboard(app)
                try await exercise(app, history)
                print("PASS UI")
            }
        } catch { print("FAIL \(error)") }
        pasteboard.releaseGlobally()
        fflush(stdout)
        NSApp.terminate(nil)
    }
    @MainActor private func exercisePasteboard(_ app:DictationApp) throws {
        try require(app.insertionMode == .automatic &&
            app.insertionMode.resolved(for:"com.google.Chrome") == .paste &&
            app.insertionMode.resolved(for:"com.openai.codex") == .paste &&
            app.insertionMode.resolved(for:"com.apple.TextEdit") == .direct &&
            app.insertionMode.resolved(for:"ru.keepcoder.Telegram") == .direct,"Default insertion mode")
        app.insertionMode = .direct
        try require(app.insertionMode.resolved(for:"com.google.Chrome") == .direct,"Direct override")
        app.insertionMode = .paste
        try require(app.insertionMode.resolved(for:"com.apple.TextEdit") == .paste,"Paste override")
        app.insertionMode = .automatic
        let cursor = CFRange(location:7,length:0)
        let next = CFRange(location:10,length:0)
        var spanReads = 0
        func verify(_ after:CFRange?, _ count:Int, _ span:String?) -> Bool {
            Editor.matchesPaste("a🙂",before:cursor,length:8,after:after,newLength:count) { start, size in
                spanReads += 1
                return start == 7 && size == 3 ? span : nil
            }
        }
        try require(verify(next,11,nil) && !verify(cursor,8,"a🙂") &&
                    !verify(nil,11,"a🙂") && spanReads == 0,"No reads without evidence")
        try require(verify(next,10,"a🙂") && verify(cursor,11,"a🙂") &&
                    !verify(next,10,"b🙂") && !verify(cursor,11,nil) && spanReads == 4,
                    "Rich editor verification at the original UTF16 offset")
        let board = NSPasteboard.withUniqueName()
        defer {TemporaryPaste.finishPending();board.releaseGlobally()}
        board.clearContents()
        guard let first = TemporaryPaste("α",board:board) else {throw Failure("Empty pasteboard")}
        try require(first.restore() && board.string(forType:.string) == nil,"Restore empty")
        let one = NSPasteboardItem(),two = NSPasteboardItem()
        let bytes = Data("{\\rtf1\\ansi Before}".utf8)
        one.setString("Before",forType:.string)
        one.setData(bytes,forType:.rtf)
        two.setString("After",forType:.string)
        board.clearContents()
        try require(board.writeObjects([one,two]),"Seed private pasteboard")
        guard let lease = TemporaryPaste("Слово",board:board) else {throw Failure("Multi-format lease")}
        try require(lease.ownsClipboard && board.string(forType:.string) == "Слово" &&
                    TemporaryPaste("overlap",board:board) == nil,"Exclusive paste")
        try require(lease.restore() && board.pasteboardItems?.count == 2 &&
            board.pasteboardItems?.first?.data(forType:.rtf) == bytes &&
            board.pasteboardItems?.first?.string(forType:.string) == "Before" &&
            board.pasteboardItems?.last?.string(forType:.string) == "After","Restore multiple formats")
        guard let newer = TemporaryPaste("Word",board:board) else {throw Failure("Second lease")}
        board.clearContents()
        board.setString("User copy",forType:.string)
        try require(newer.restore() && board.string(forType:.string) == "User copy","Respect newer copy")
        board.clearContents()
        board.setData(Data(),forType:NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let stamp = board.changeCount
        try require(TemporaryPaste("Skip",board:board) == nil && board.changeCount == stamp,"Protected board")
        print("PASS modes, empty and multi-item clipboard, overlap, newer copy, protected data")
    }
    // The chrome phase alone opts into an OS hotkey and a temporary general pasteboard.
    // Always use a new profile and an unguessable local fixture title, never an existing tab.
    @MainActor private func beginPreview(_ app:DictationApp, fixture:@escaping () -> Bool) {
        previewFixture = fixture
        defaults.set(true,forKey:"hasKey")
        defaults.set(true,forKey:"context")
        app.setOffline(false)
        app.pin(true)
    }
    @MainActor private func endPreview(_ app:DictationApp) {
        app.pin(false)
        previewFixture = nil
        defaults.removeObject(forKey:"hasKey")
        defaults.removeObject(forKey:"context")
        app.setOffline(true)
    }
    @MainActor private func expectPreview(_ app:DictationApp, _ expected:Bool, _ label:String) async throws {
        try await Task.sleep(for:.milliseconds(350))
        for _ in 0..<12 where app.dot.hintAvailable != expected {
            try await Task.sleep(for:.milliseconds(75))
        }
        try require(previewFixture?() == true && app.dot.phase == .idle && app.dot.hintAvailable == expected,label)
    }

    @MainActor private func exerciseChrome(_ app:DictationApp) async throws {
        try require(AXIsProcessTrusted() && CGPreflightPostEventAccess(),"Chrome requires AX and event posting")
        app.finishIntro()
        sample = "word"
        app.setOffline(true)
        let hotkey = Hotkey(code:UInt32(kVK_ANSI_J),mods:UInt32(controlKey | optionKey | shiftKey | cmdKey))
        try require(app.register(hotkey) == noErr,"Chrome test shortcut")
        let title = "Voice Dictation " + UUID().uuidString
        let fixture = output.appendingPathComponent("fixture.html")
        let page = """
        <!doctype html><meta charset="utf-8"><title>\(title)</title>
        <textarea autofocus rows="4" cols="52"></textarea>
        <p><input type="text"></p><input type="search" autocomplete="on">
        <div contenteditable="true">Test</div><input type="password"><input type="text" autocomplete="one-time-code">
        """
        try Data(page.utf8).write(to:fixture,options:.withoutOverwriting)
        let browser = Process()
        browser.executableURL = URL(fileURLWithPath:"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        browser.arguments = ["--user-data-dir="+output.appendingPathComponent("profile").path,
            "--no-first-run","--no-default-browser-check","--disable-sync","--disable-background-networking",
            "--disable-search-engine-choice-screen","--new-window",fixture.absoluteString]
        browser.standardOutput = FileHandle.nullDevice
        browser.standardError = FileHandle.nullDevice
        try browser.run()
        let pid = browser.processIdentifier
        defer {
            insertion = nil
            if browser.isRunning {NSRunningApplication(processIdentifier:pid)?.terminate()}
        }
        let root = AXUIElementCreateApplication(pid)
        func attr(_ item:AXUIElement,_ name:String) -> CFTypeRef? {
            var value:CFTypeRef?
            return AXUIElementCopyAttributeValue(item,name as CFString,&value) == .success ? value:nil
        }
        func inFixture() -> Bool {
            guard browser.isRunning, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let w = attr(root,kAXFocusedWindowAttribute),CFGetTypeID(w) == AXUIElementGetTypeID(),
                  let name = attr(w as! AXUIElement,kAXTitleAttribute) as? String else {return false}
            return name.contains(title)
        }
        func wait(_ ms:Int=250) async throws {try await Task.sleep(for:.milliseconds(ms))}
        for i in 0..<90 {
            if inFixture() {break}
            if i % 10 == 5 {NSRunningApplication(processIdentifier:pid)?.activate()}
            try await wait(100)
        }
        try require(inFixture(),"Isolated Chrome window")
        try await wait(700)
        func value() -> String? {
            guard inFixture(),let f = attr(root,kAXFocusedUIElementAttribute),
                  CFGetTypeID(f) == AXUIElementGetTypeID() else {return nil}
            return attr(f as! AXUIElement,kAXValueAttribute) as? String
        }
        func key(_ code:Int,_ flags:CGEventFlags=[]) async throws {
            try require(inFixture(),"Lost fixture focus")
            for down in [true,false] {
                guard let e = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down) else {throw Failure("Key event")}
                e.flags = flags
                e.postToPid(pid)
            }
            try await wait()
        }
        func target() -> Insertion? {
            guard inFixture(),let ed = Editor.capture(allowReplacement:true,mode:app.insertionMode),
                  ed.pid == pid, ed.method == .paste else {return nil}
            return ed.insertion()
        }
        insertion = target
        func paste(_ text:String,_ expected:String) async throws {
            guard let session = target() else {throw Failure("Chrome target")}
            try await wait()
            let status = await session.insertAndVerify(text,inlineWord:false)
            try require(status == .confirmed && value() == expected,"Chrome paste: \(status)")
            let second = await session.insertAndVerify(text,inlineWord:false)
            try require(second == .skipped && value() == expected,"Duplicate paste")
        }
        try require(value() == "" && target() != nil,"Empty textarea")
        guard let down = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(hotkey.code),keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(hotkey.code),keyDown:false)
        else {throw Failure("Hotkey events")}
        down.flags = [.maskCommand,.maskAlternate,.maskControl,.maskShift]
        up.flags = down.flags
        down.post(tap:.cghidEventTap)
        try await wait(900)
        up.post(tap:.cghidEventTap)
        try require(app.active != nil && app.target != nil,"Chrome global hotkey")
        let word = try await waitForResult(app,since:ProcessInfo.processInfo.systemUptime)
        try require(word == "Молоко." && value() == word,"Parakeet into Chrome")
        print("PASS Chrome global hotkey to Parakeet to paste")
        beginPreview(app,fixture:inFixture)
        defer {endPreview(app)}
        try await expectPreview(app,true,"Chrome readable textarea")
        try capture(app.dot.panel,"chrome-context")
        try await key(kVK_ANSI_A,.maskCommand)
        try await expectPreview(app,false,"Chrome selection")
        print("PASS Chrome idle brackets and selection")
        try await paste("Привет 🙂","Привет 🙂")
        try await key(kVK_LeftArrow)
        try await paste("мир ","Привет мир 🙂")
        try await key(kVK_ANSI_A,.maskCommand)
        try await paste("Hello\nМир","Hello\nМир")
        try await key(kVK_Tab)
        try await expectPreview(app,false,"Chrome empty field")
        try await paste("Text","Text")
        try await key(kVK_Tab)
        try await paste("Поиск","Поиск")
        try await key(kVK_Tab)
        try await key(kVK_ANSI_A,.maskCommand)
        try await paste("Пример","Пример")
        guard let previous = target() else {throw Failure("Missing contenteditable")}
        try await key(kVK_Tab)
        previous.validate()
        try await expectPreview(app,false,"Chrome password hint")
        try require(inFixture() && Editor.capture() == nil && !previous.valid,"Password and changed field")
        try await key(kVK_Tab)
        try require(inFixture() && Editor.capture() == nil,"One-time-code field is not an insertion target")
        print("PASS Chrome selection, emoji, cursor, multiline, input, search autocomplete, contenteditable, password and one-time code")
        try await key(kVK_ANSI_L,.maskCommand)
        try await paste("https://example.invalid/fixture","https://example.invalid/fixture")
        try await expectPreview(app,false,"Chrome address bar hint")
        try await key(kVK_Escape)
        print("PASS Chrome address bar")
    }

    @MainActor private func exerciseQuick(_ app:DictationApp) async throws {
        app.finishIntro()
        app.openPreferences()
        sample = "word"
        let quick = app.quick
        try require(!quick.enabled && quick.item == nil && NSApp.activationPolicy() == .regular,"Menu default and Dock")
        defaults.set("unknown",forKey:"quickSection")
        try require(quick.section == .history,"Unknown section falls back to history")
        defaults.removeObject(forKey:"quickSection")
        var requests = 0
        transport = { _ in requests += 1; throw CloudError.disabled }
        defaults.set(true,forKey:"hasKey")
        app.editOptions.prompt = "Draft"
        func signal(_ name:String) throws {
            try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to:output.appendingPathComponent(name))
        }
        try signal("ready")
        for _ in 0..<160 {
            if quick.panel?.isVisible == true { break }
            if quick.enabled && FileManager.default.fileExists(atPath:output.appendingPathComponent("open").path) {
                quick.item?.button?.performClick(nil)
            }
            try await Task.sleep(for:.milliseconds(75))
        }
        guard let panel = quick.panel, panel.isVisible,let button = quick.item?.button else { throw Failure("Open quick panel") }
        try require(button.image?.isTemplate == true && !panel.canBecomeKey && !panel.isKeyWindow,"Template or focus")
        panel.appearance = NSAppearance(named:.aqua)
        try await Task.sleep(for:.milliseconds(400))
        try captureView(button,"quick-icon")
        try require(quick.section == .history,"Default to recent history")
        try capture(panel,"quick-empty")
        let top = panel.frame.maxY
        guard let history = app.history else { throw Failure("Quick history") }
        let manual = "Проверить звук перед эфиром.\n" + String(repeating:"Вторая строка. ",count:20)
        let now = Date()
        let rows = [
            Entry(id:UUID(),date:now,text:"Встречу перенесли на пятницу."),
            Entry(id:UUID(),date:now.addingTimeInterval(-120),text:"Оригинал",processed:"Правка",manual:manual),
            Entry(id:UUID(),date:now.addingTimeInterval(-240),text:nil,status:"interrupted"),
            Entry(id:UUID(),date:now.addingTimeInterval(-360),text:"Четвёртая запись")
        ]
        for row in rows { try history.save(row) }
        app.objectWillChange.send()
        try await Task.sleep(for:.milliseconds(300))
        try capture(panel,"quick-history")
        try require(panel.frame.maxY == top && pasteboard.string(forType:.string) == nil,"History anchor and untouched clipboard")
        try Data(rows.map { $0.id.uuidString }.joined(separator:"\n").utf8).write(to:output.appendingPathComponent("entries"),options:.atomic)
        for _ in 0..<120 where quick.section != .statistics { try await Task.sleep(for:.milliseconds(50)) }
        try require(quick.section == .statistics && pasteboard.string(forType:.string) == manual,"Copy whole manual result")
        try await Task.sleep(for:.milliseconds(250))
        try capture(panel,"quick-statistics")
        try require(panel.frame.maxY == top && app.detail == .preferences,"Sections preserve anchor and main pane")
        try signal("summary")
        for _ in 0..<120 where quick.section != .settings { try await Task.sleep(for:.milliseconds(50)) }
        try require(quick.section == .settings && panel.isVisible,"Switch in place to settings")
        for row in rows { try history.delete(row.id) }
        app.objectWillChange.send()
        try await Task.sleep(for:.milliseconds(300))
        try require(panel.frame.maxY == top,"Settings anchor")
        print("PASS quick sections, copy, anchor and main pane")
        try capture(panel,"quick-light")
        let initial = panel.frame
        panel.setContentSize(NSSize(width:initial.width,height:300))
        try capture(panel,"quick-compact")
        try signal("compact")
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath:output.appendingPathComponent("scrolled").path) { break }
            try await Task.sleep(for:.milliseconds(50))
        }
        try capture(panel,"quick-scrolled")
        panel.setFrame(initial,display:true)
        defaults.set(false,forKey:"hasKey")
        app.objectWillChange.send()
        try await Task.sleep(for:.milliseconds(250))
        try capture(panel,"quick-setup")
        try require(panel.frame.height >= initial.height && panel.frame.maxY == initial.maxY,"Setup link stays anchored")
        defaults.set(true,forKey:"hasKey")
        app.editBinding(\.model).wrappedValue = "gpt-4.1-mini"
        try require(app.savedEdit.model == "gpt-4.1-mini","Model selection")
        let choices = app.choices
        app.choices = ["gpt-6-luna"]
        try await Task.sleep(for:.milliseconds(250))
        try capture(panel,"quick-unavailable")
        app.choices = choices
        app.editBinding(\.model).wrappedValue = "gpt-6-luna"
        try capture(app.home,"quick-settings")
        panel.appearance = NSAppearance(named:.darkAqua)
        try await Task.sleep(for:.milliseconds(350))
        try signal("started")
        var sawRecording = false
        var sawCancel = false
        var sawProcessing = false
        let start = ContinuousClock.now
        for i in 0..<260 {
            try await Task.sleep(until:start.advanced(by:.milliseconds(i*100)),clock:.continuous)
            try capture(panel,String(format:"quick-%03d",i))
            if app.recording != nil {
                if !sawRecording {
                    try captureView(button,"quick-icon-recording")
                    try capture(panel,"quick-recording")
                    sawRecording = true
                }
                try require(quick.indicatingRecording && !app.canChangeRecognition,"Recording indicator")
                app.offlineBinding.wrappedValue = false
                try require(app.offline,"Offline lock")
            } else if app.active != nil {
                try require(!quick.indicatingRecording && !app.canChangeRecognition,"Processing lock")
                sawProcessing = true
            } else if sawRecording && app.history?.rows.isEmpty == true {
                sawCancel = true
            } else if app.history?.rows.first?.text == "Молоко." {
                try require(sawRecording && sawCancel && sawProcessing,"Recording lifecycle")
                print("PASS cancel, stop, Parakeet, frames=\(i+1)")
                break
            }
        }
        try require(app.history?.rows.first?.text == "Молоко." && requests == 0,"Local result and no HTTP")
        try require(app.dot.pinned && app.savedEdit.enabled && app.savedEdit.fast && app.savedEdit.decide &&
            app.savedEdit.prompt == EditSettings().prompt && app.editOptions.prompt == "Draft","Shared edits with draft")
        try require(!panel.isKeyWindow && app.home.isKeyWindow,"Main window focus")
        button.performClick(nil)
        try require(!panel.isVisible,"Repeat press closes")
        for screen in NSScreen.screens {
            let visible = screen.visibleFrame
            let anchor = NSRect(x:visible.maxX-24,y:visible.maxY,width:24,height:22)
            let rect = QuickPanel.frame(anchor:anchor,visible:visible,height:panel.frame.height)
            panel.setFrame(rect,display:true)
            try require(visible.contains(panel.frame),"Fit menu on display")
        }
        print("PASS geometry displays=\(NSScreen.screens.count)")
        button.performClick(nil)
        try require(quick.section == .history && panel.isVisible,"History restored after recording")
        Language.russian = false
        app.objectWillChange.send()
        try await Task.sleep(for:.milliseconds(280))
        try capture(panel,"quick-en")
        if let outside = NSEvent.mouseEvent(with:.otherMouseDown,location:NSPoint(x:8,y:8),modifierFlags:[],
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:app.home.windowNumber,context:nil,
            eventNumber:0,clickCount:1,pressure:1) {
            NSApp.sendEvent(outside)
        }
        try require(!panel.isVisible,"Outside click dismiss")
        button.performClick(nil)
        try require(quick.section == .history,"Outside click preserves selection")
        quick.section = .statistics
        app.openPreferences()
        try require(!panel.isVisible,"Settings dismiss")
        try signal("done")
    }
    @MainActor private func exerciseMotion(_ app:DictationApp) async throws {
        app.finishIntro()
        app.home.appearance = NSAppearance(named:.darkAqua)
        app.home.setContentSize(NSSize(width:1150,height:680))
        app.home.makeKeyAndOrderFront(nil)
        try await Task.sleep(for:.milliseconds(500))
        let file = try AVAudioFile(forReading:fixtures.appendingPathComponent("en.m4a"))
        let converted = output.appendingPathComponent("encoded.m4a")
        let writer = try CaptureWriter(url:converted,source:file.processingFormat)
        let input = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1024)!
        while file.framePosition < file.length {
            try file.read(into:input)
            if input.frameLength == 0 { break }
            writer.accept(input)
        }
        try require(writer.finish(),"AAC finalize")
        let encoded = try AVAudioFile(forReading:converted)
        let delta = abs(Double(encoded.length)/encoded.processingFormat.sampleRate-Double(file.length)/file.processingFormat.sampleRate)
        try require(encoded.processingFormat.sampleRate == 24000 && delta < 0.3,"24 kHz AAC and duration")
        print("PASS converter + 24kHz AAC duration delta=\(delta)")
        defaults.set(true,forKey:"hasKey")
        var options = EditSettings()
        options.enabled = true
        defaults.set(try JSONEncoder().encode(options),forKey:"editing")
        transport = { request in
            if request.url?.lastPathComponent == "transcriptions" {
                try await Task.sleep(for:.milliseconds(1550))
                return (Data(#"{"text":"A rainbow is a meteorological phenomenon."}"#.utf8),200)
            }
            try await Task.sleep(for:.milliseconds(1860))
            return (Data(#"{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"A rainbow is a meteorological phenomenon."}]}]}"#.utf8),200)
        }
        guard let mark = app.dot.homeMark else { throw Failure("No live dictation control") }
        var draws: [(time:Double,volume:Double,home:Bool)] = []
        app.dot.mark.onDraw = { frame in
            guard frame.state == .record else { return }
            draws.append((ProcessInfo.processInfo.systemUptime,frame.volume,app.home.isVisible))
        }
        defer { app.dot.mark.onDraw = nil }
        var phases = Set<Phase>()
        var frameNumber = 0
        let start = ContinuousClock.now
        for index in 0..<310 {
            try await Task.sleep(until:start.advanced(by:.milliseconds(index*50)),clock:.continuous)
            if index == 16 {
                let key = Hotkey(code:UInt32(kVK_ANSI_J),mods:UInt32(controlKey | optionKey | shiftKey | cmdKey))
                try require(app.register(key) == noErr,"Motion shortcut")
                try await hold(app)
            }
            if index == 100 { app.home.orderOut(nil) }
            if index == 150 { app.home.makeKeyAndOrderFront(nil) }
            if index == 210 { try await release(app) }
            if index == 80 || index == 232 || index == 270 {
                try capture(app.home,"home-\(index)")
                try capture(app.dot.panel,"bar-\(index)")
            }
            phases.insert(app.dot.phase)
            guard mark.window == app.home,let bitmap = mark.bitmapImageRepForCachingDisplay(in:mark.bounds) else { throw Failure("Live mark") }
            mark.cacheDisplay(in:mark.bounds,to:bitmap)
            guard let png = bitmap.converting(to:.sRGB, renderingIntent:.relativeColorimetric)?.representation(using:.png,properties:[:]) else { throw Failure("Mark bitmap") }
            try png.write(to:output.appendingPathComponent(String(format:"mark-%03d.png",frameNumber)))
            frameNumber += 1
        }
        try require(phases.isSuperset(of:[.idle,.record,.recognize,.edit,.copyReady]),"All motion phases")
        for home in [false,true] {
            let samples = draws.filter { $0.home == home }
            try require(samples.count > 10,"Missing floating panel draws, home visible=\(home)")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                try require(samples.contains { $0.volume > 0.05 },"No reaction on floating panel")
            }
            let gaps = zip(draws,draws.dropFirst()).compactMap { a,b in
                a.home == home && b.home == home ? b.time-a.time : nil
            }
            print("PASS panel home=\(home) draws=\(samples.count) maxGapMs=\(Int((gaps.max() ?? 0)*1000))")
        }
        for i in 1..<(draws.count-1) where draws[i].volume == 0 {
            try require(draws[i-1].volume == 0 || draws[i+1].volume == 0,"Single silent frame")
        }
        print("PASS frames=\(frameNumber), real synthetic PCM, mocked cloud and edit")
    }

    @MainActor private func exerciseTextEdit(_ app: DictationApp) async throws {
        guard AXIsProcessTrusted() else { throw Failure("Accessibility required") }
        try require(LocalSpeech.installed, "Local model required")
        let document = output.appendingPathComponent("DictationApp-\(UUID().uuidString).txt")
        let original = "Купить  сегодня"
        try Data(original.utf8).write(to: document, options: .withoutOverwriting)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit")
        let process = try await NSWorkspace.shared.open([document], withApplicationAt:
            URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: configuration)
        let pid = process.processIdentifier
        try require(!existing.contains { $0.processIdentifier == pid }, "Refusing existing TextEdit")

        func focused() -> Editor? {
            guard !process.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let editor = Editor.capture(allowReplacement:true), editor.pid == pid,
                  let path = attribute(editor.window, kAXDocumentAttribute) as? String,
                  let url = URL(string: path), url.isFileURL,
                  url.resolvingSymlinksInPath().path == document.resolvingSymlinksInPath().path else { return nil }
            return editor
        }
        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        func matches(_ text: String) -> Bool {
            guard let editor = focused() else { return false }
            return attribute(editor.field, kAXValueAttribute) as? String == text
        }
        func move(_ location: Int) throws {
            var range = CFRange(location: location, length: 0)
            guard matches(original), let editor = focused(), let value = AXValueCreate(.cfRange, &range),
                  AXUIElementSetAttributeValue(editor.field, kAXSelectedTextRangeAttribute as CFString, value) == .success
            else { throw Failure("Cannot position synthetic caret") }
        }
        for _ in 0..<50 {
            if matches(original) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try require(matches(original), "Isolated document not confirmed")
        try move(7)
        try await Task.sleep(for:.milliseconds(220))
        beginPreview(app) { focused() != nil }
        try await expectPreview(app,true,"TextEdit readable cursor")
        try capture(app.dot.panel,"textedit-context")
        var selected = CFRange(location:0,length:6)
        guard let field = focused()?.field, let selectedValue = AXValueCreate(.cfRange,&selected),
              AXUIElementSetAttributeValue(field,kAXSelectedTextRangeAttribute as CFString,selectedValue) == .success
        else {throw Failure("Select synthetic word")}
        try await expectPreview(app,false,"TextEdit selection must clear context")
        try move(7)
        try await expectPreview(app,true,"TextEdit caret must restore context")
        endPreview(app)
        print("PASS TextEdit idle brackets, selection and caret")
        let prompt = focused()?.insertion().context()
        print("TextEdit context available=\(prompt?.contains("Купить") == true && prompt?.contains("сегодня") == true)")
        sample = "word"
        let key = Hotkey(code:UInt32(kVK_ANSI_J),mods:UInt32(controlKey | optionKey | shiftKey | cmdKey))
        try require(app.register(key) == noErr,"TextEdit shortcut")
        defaults.set(true, forKey: "inlineWord")
        insertion = { focused()?.insertion() }
        defer { insertion = nil }
        app.quick.setEnabled(true)
        app.quick.item?.button?.performClick(nil)
        try await Task.sleep(for:.milliseconds(250))
        try require(app.quick.panel?.isVisible == true && focused() != nil,"Quick panel keeps TextEdit focused")
        defer { app.quick.setEnabled(false) }
        for scenario in ["cancel", "move", "insert"] {
            try move(7)
            try await Task.sleep(for: .milliseconds(220))
            try require(focused()?.caret.location == 7 && matches(original), "Original caret")
            try await hold(app)
            try require(app.target != nil, "Missing target")
            if scenario == "cancel" {
                try menu(app, "Отменить диктовку")
                try await release(app)
                try require(app.active == nil && matches(original), "Cancel")
            } else {
                if scenario == "move" {
                    try move(2)
                    try await Task.sleep(for: .milliseconds(300))
                    try move(7)
                }
                let start = ProcessInfo.processInfo.systemUptime
                try await release(app)
                _ = try await waitForResult(app, since: start)
                try require(matches(scenario == "move" ? original : "Купить молоко сегодня"),
                            "Unexpected synthetic result: " + scenario)
            }
            print("PASS TextEdit case " + scenario)
        }
        let expected = "Купить молоко сегодня"
        guard matches(expected),let editor = focused() else { throw Failure("TextEdit focus") }
        var range = CFRange(location:7,length:0)
        guard let value = AXValueCreate(.cfRange,&range),
              AXUIElementSetAttributeValue(editor.field,kAXSelectedTextRangeAttribute as CFString,value) == .success else { throw Failure("Caret") }
        try await Task.sleep(for:.milliseconds(230))
        let multiline = "Hello 🙂\nПривет "
        guard matches(expected),let current = focused(),current.caret.location == 7,
              current.insertion().insert(multiline) == .confirmed,
              matches("Купить "+multiline+"молоко сегодня") else { throw Failure("Multilingual insertion") }
        print("PASS TextEdit Cyrillic English emoji multiline")
        let currentValue = "Купить "+multiline+"молоко сегодня"
        var selection = CFRange(location:7,length:(multiline+"молоко").utf16.count)
        guard matches(currentValue),let area = focused(),let selected = AXValueCreate(.cfRange,&selection),
              AXUIElementSetAttributeValue(area.field,kAXSelectedTextRangeAttribute as CFString,selected) == .success
              else { throw Failure("TextEdit selection") }
        try await Task.sleep(for:.milliseconds(220))
        guard matches(currentValue),Editor.capture() == nil,
              let selectedField = focused(),selectedField.caret.length == selection.length else { throw Failure("Protected selection") }
        try await hold(app)
        try require(app.target?.contextAvailable == false && matches(currentValue),"No context during replacement")
        let start = ProcessInfo.processInfo.systemUptime
        try await release(app)
        let result = try await waitForResult(app,since:start)
        try require(matches("Купить " + result + " сегодня") && app.copyID == nil,"Replace exact selection")
        print("PASS TextEdit selection replacement")
    }

    @MainActor private func screenshot(_ app: DictationApp, _ name: String) async throws {
        try await Task.sleep(for:.milliseconds(180))
        try capture(app.home, name)
    }

    @MainActor private func checkConflict(_ app: DictationApp) async throws {
        let saved = defaults.data(forKey:"shortcut")
        let old = app.holdID
        var blocker: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(cmdKey | controlKey | optionKey),
                                         EventHotKeyID(signature: 0x54455354, id: 1),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &blocker)
        guard result == noErr, let blocker else { throw Failure("Reserve conflict key: \(result)") }
        defer { UnregisterEventHotKey(blocker) }
        app.configure()
        try configure(app.home, kVK_ANSI_L, "l")
        app.saveShortcutCapture()
        try require(app.holdID == old && app.shortcutCapture?.error != nil && app.keys[.hold] != nil
                    && defaults.data(forKey:"shortcut") == saved, "Conflict must preserve binding")
        try require(app.shortcutCapture?.error?.contains("занято") == true,"Conflict feedback")
        try await screenshot(app,"shortcut-conflict")
        app.cancelShortcutCapture()
        print("PASS Carbon conflict preserved active and stored key")
    }

    @MainActor private func checkShortcutChoices(_ app: DictationApp) async throws {
        try await checkConflict(app)
        let attempt = app.nextHotkeyId
        app.configure()
        try configure(app.home, kVK_Space, " ", .option)
        try require(app.shortcutCapture?.pending?.title == "⌥Space" && app.nextHotkeyId == attempt,"Option-Space staged")
        app.saveShortcutCapture()
        try require(app.nextHotkeyId == attempt + 1,"Option-Space reached Carbon")
        if app.holdID == attempt {
            try require(app.keys[.hold]?.shortcut.title == "⌥Space" && app.shortcutCapture == nil,"Option-Space saved")
            print("PASS Option-Space registered")
        } else {
            try require(app.shortcutCapture?.error != nil && app.keys[.hold]?.shortcut.code == UInt32(kVK_ANSI_K),"System refusal")
            app.cancelShortcutCapture()
            print("Option-Space refused by macOS")
        }
        try await screenshot(app,"shortcut-option-space")

        for (code, name, flags) in [(kVK_F17, "\u{F714}", NSEvent.ModifierFlags()),
                                     (kVK_F18, "\u{F715}", NSEvent.ModifierFlags.shift)] {
            let previous = app.holdID
            let stored = defaults.data(forKey:"shortcut")
            let next = app.nextHotkeyId
            app.configure()
            try configure(app.home, code, name, flags)
            try require(app.shortcutCapture?.pending?.code == UInt32(code) && app.nextHotkeyId == next
                        && defaults.data(forKey:"shortcut") == stored, "No registration before confirmation")
            try require(app.shortcutCapture?.warning?.contains("набору") == true,"Warning visible")
            if flags.isEmpty { try await screenshot(app,"shortcut-confirm") }
            try await press(previous)
            try require(app.active == nil && app.shortcutCapture != nil,"Existing hotkey captured without starting dictation")
            app.cancelShortcutCapture()
            try require(app.shortcutCapture == nil && app.holdID == previous
                        && defaults.data(forKey:"shortcut") == stored, "Cancel keeps previous shortcut")
            app.configure()
            try configure(app.home, code, name, flags)
            app.saveShortcutCapture()
            try require(app.holdID == next && app.keys[.hold]?.shortcut.code == UInt32(code)
                        && app.shortcutCapture == nil,"Confirmed shortcut")
            print("PASS single/shift key cancel and confirm")
        }
        app.configure()
        try configure(app.home,kVK_Escape,"\u{1B}",[])
        try require(app.shortcutCapture?.pending?.isPlainEscape == true,"Esc confirmation")
        try await screenshot(app,"shortcut-escape")
        app.saveShortcutCapture()
        try require(app.keys[.hold]?.shortcut.isPlainEscape == true,"Assign Esc")
        app.openHistory()
        try await hold(app)
        try require(app.recording != nil && app.escape == nil && app.dot.status.contains("меню"),
                    "Esc starts without a second cancellation binding")
        try menu(app,"Отменить диктовку")
        try await release(app)
        try require(app.active == nil,"Menu cancellation with Esc bound")
        try menu(app,"Удержание · Esc…")
        print("PASS hold Esc and menu cancellation")
    }

    @MainActor private func exerciseASR(_ app: DictationApp, _ history: History) async throws {
        let window = app.home!
        func press(_ name: String, _ element: AnyObject) -> Bool {
            if element.accessibilityIdentifier?() == name { return element.accessibilityPerformPress?() == true }
            return (element.accessibilityChildren?() ?? []).contains { press(name, $0 as AnyObject) }
        }
        func click(_ name: String) async throws {
            try require(press(name, window), "Press " + name)
            try await Task.sleep(for: .milliseconds(280))
        }
        func install(_ model: SpeechPackage) async throws {
            try await click("download-" + model.rawValue)
            for _ in 0..<1000 {
                if app.setup == nil || app.downloadPercent > 0 { break }
                try await Task.sleep(for: .milliseconds(80))
            }
            try await screenshot(app, "loading-" + model.rawValue)
            await app.setup?.value
            try require(LocalSpeech.store.location(model) != nil, "Install " + model.name)
            print("Installed", model.name)
            fflush(stdout)
        }
        func bench(_ model: SpeechPackage) async throws {
            try require(app.localModel == model && app.offline, "Local only")
            let clips = try FileManager.default.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "m4a" }.sorted { $0.path < $1.path }
            try require(clips.count == 12, "Expected 12 AAC fixtures")
            for hints in [false, true] {
                app.wordsBinding.wrappedValue = hints
                try require(app.useCustomWords == hints, "Word toggle")
                for clip in clips {
                    let entry = Entry(id: UUID(), date: Date())
                    try FileManager.default.copyItem(at: clip, to: history.audio(entry.id))
                    try history.save(entry)
                    app.retry(entry)
                    await app.task?.value
                    guard let row = history.rows.first(where: { $0.id == entry.id }),
                          row.source == model.name, let result = row.text else { throw Failure("No local result " + clip.lastPathComponent) }
                    print("ASR", model.rawValue, hints, clip.deletingPathExtension().lastPathComponent,
                          row.recognitionMS ?? -1, result, separator: "\t")
                    fflush(stdout)
                    if hints && ["ru1","ru3","ru4","en1","en4","mixed4"].contains(clip.deletingPathExtension().lastPathComponent) {
                        let tokens = result.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                        try require(Set(tokens).isDisjoint(with: app.words.map { $0.lowercased() }), "False vocabulary insertion")
                    }
                }
            }
        }
        guard !LocalSpeech.store.legacy else { throw Failure("Shared cache in test") }
        Language.russian = false
        app.finishIntro()
        app.openPreferences()
        var requests = 0
        transport = { _ in requests += 1; throw URLError(.cannotConnectToHost) }
        defaults.set(true, forKey: "hasKey")
        func checkFallback(_ model: SpeechPackage) async throws {
            try require(requests == 0, "Offline request")
            guard let example = history.rows.first else { throw Failure("Missing example") }
            app.offlineBinding.wrappedValue = false
            app.retry(example)
            await app.task?.value
            let row = history.rows.first { $0.id == example.id }
            try require(requests == 1 && row?.fallback == true && row?.source == model.name, "Local fallback")
            print("PASS offline and simulated network failure", model.name)
            requests = 0
            app.offlineBinding.wrappedValue = true
        }
        app.offlineBinding.wrappedValue = true
        window.setContentSize(NSSize(width: 930, height: 1040))
        window.appearance = NSAppearance(named: .aqua)
        for word in ["Захарова","Kubernetes","Linnea","Docker","GitHub","Сосновка","Dockyard"] {
            try app.dictionary?.update(nil, value: word)
        }
        app.words = app.dictionary?.terms ?? []
        try await screenshot(app, "light-closed")
        try await click("local-models")
        try await screenshot(app, "light-expanded")
        if CommandLine.arguments.last != "asr-parakeet" {
            try await click("download-tiny")
            try await click("cancel-model")
            await app.setup?.value
            try require(!app.localReady, "Cancellation")
            try await install(.tiny)
            try await screenshot(app, "light-selected")
            try await bench(.tiny)
            try await checkFallback(.tiny)
            window.appearance = NSAppearance(named: .darkAqua)
            try await screenshot(app, "dark-selected")
            try await click("local-models")
            try await screenshot(app, "dark-closed")
            if CommandLine.arguments.last == "asr-tiny" { return }
            try await click("local-models")
        }
        window.appearance = NSAppearance(named: .darkAqua)
        try await install(.parakeet)
        try await click("choose-parakeet")
        try await install(.vocabulary)
        try await screenshot(app, "dark-expanded")
        try await bench(.parakeet)
        try require(requests == 0, "Offline request")
        try require(await LocalSpeech.shared.scoringRuns == 12, "CTC rescoring")
        try await checkFallback(.parakeet)
        if CommandLine.arguments.last == "asr-parakeet" { return }
        try await click("choose-tiny")
        try await click("local-models")
        try await screenshot(app, "dark-closed")
        try require(app.offline && app.localModel == .tiny, "Reversible choice")
        app.changePackage(.tiny, remove: true)
        await app.setup?.value
        try require(app.offline && app.localModel == .parakeet && app.localReady && app.words.count == 7, "Removal selection")
        try await screenshot(app, "dark-after-removal")
        try await click("local-models")
        try await install(.tiny)
        try await click("choose-tiny")
        app.changePackage(.parakeet, remove: true)
        await app.setup?.value
        try require(app.localModel == .tiny && app.showVocabularyPackage && !LocalSpeech.installed, "Orphaned CTC")
        app.changePackage(.vocabulary, remove: true)
        await app.setup?.value
        try require(!app.showVocabularyPackage && app.localReady && app.offline, "Independent CTC removal")
    }

    @MainActor private func exerciseInsertionHelp(_ app: DictationApp) async throws {
        // Walk only our own NSWindow. No system-wide AX client or synthesized global input.
        func press(_ identifier:String, in element:AnyObject) -> Bool {
            if element.accessibilityIdentifier?() == identifier { return element.accessibilityPerformPress?() == true }
            for child in element.accessibilityChildren?() ?? [] {
                if press(identifier,in:child as AnyObject) { return true }
            }
            return false
        }
        try require(app.firstLaunch && app.detail == .preferences, "Onboarding")
        let home = app.home!
        home.setContentSize(NSSize(width:930,height:620))
        for (guide, russian, name) in [(InsertionGuide.perApp,true,"ru"),(.perApp,false,"en"),(.accessibility,true,"legacy")] {
            home.appearance = NSAppearance(named:russian ? .darkAqua : .aqua)
            insertionGuide = guide
            Language.russian = russian
            app.rebuildMenu()
            try await screenshot(app,"insertion-" + name)
            openedGuide = nil
            if guide == .accessibility {
                try menu(app,guide.buttonTitle)
            } else {
                let id = russian ? "insertion-help-settings" : "insertion-help-home"
                try require(press(id,in:home), "Press " + id)
            }
            try await Task.sleep(for:.milliseconds(500))
            guard let sheet = home.attachedSheet else { throw Failure("Missing insertion help sheet") }
            try capture(sheet,"guide-" + name)
            try require(openedGuide == nil && press("insertion-open-settings",in:sheet),"Settings button")
            try await Task.sleep(for:.milliseconds(150))
            try require(openedGuide == guide && app.active == nil, "Isolated settings action")
            app.showingInsertionHelp = false
            try await Task.sleep(for:.milliseconds(400))
            try require(home.attachedSheet == nil, "Dismiss help")
            if app.firstLaunch { app.finishIntro(); app.openPreferences() }
        }
    }

    @MainActor private func exerciseInlineShortcuts(_ app: DictationApp) async throws {
        app.finishIntro()
        app.openPreferences()
        let home = app.home!
        home.setContentSize(NSSize(width:1100,height:680))
        try await screenshot(app,"shortcut-empty")
        NSApp.activate(ignoringOtherApps:true)
        home.makeKeyAndOrderFront(nil)
        try await Task.sleep(for:.milliseconds(300))
        try require(home.isKeyWindow,"Test window must be key")
        app.configure()
        try require(app.detail == .preferences && app.home === home && app.shortcutCapture?.mode == .hold,
                    "Capture in existing main window")
        try await screenshot(app,"shortcut-listening")
        try require(app.shortcutCapture != nil,"Capture cancelled after layout (key=\(home.isKeyWindow), active=\(NSApp.isActive))")
        let next = app.nextHotkeyId
        try configure(home,kVK_ANSI_J,"j")
        try require(app.shortcutCapture?.pending?.code == UInt32(kVK_ANSI_J) && app.keys[.hold] == nil
                    && app.nextHotkeyId == next,"Capture must not register before save; pending=\(String(describing:app.shortcutCapture?.pending)), key=\(home.isKeyWindow), active=\(NSApp.isActive)")
        try await screenshot(app,"shortcut-candidate")
        app.saveShortcutCapture()
        try require(app.keys[.hold]?.shortcut.code == UInt32(kVK_ANSI_J)
                    && app.shortcutCapture == nil && defaults.data(forKey:"shortcut") != nil,"Save hold")
        app.configurePress()
        try configure(home,kVK_ANSI_K,"k")
        app.saveShortcutCapture()
        try require(app.keys[.press]?.shortcut.code == UInt32(kVK_ANSI_K),"Save toggle")
        try await screenshot(app,"shortcut-saved")

        let old = app.holdID
        let stored = defaults.data(forKey:"shortcut")
        app.configure()
        try await press(app.keys[.press]!.id)
        try require(app.active == nil && app.shortcutCapture?.pending?.code == UInt32(kVK_ANSI_K),
                    "Registered combination captured without starting microphone")
        app.saveShortcutCapture()
        try require(app.shortcutCapture?.error != nil && app.holdID == old && defaults.data(forKey:"shortcut") == stored,
                    "Duplicate preserves old binding")
        try await screenshot(app,"shortcut-duplicate")
        app.cancelShortcutCapture()
        app.configure()
        try configure(home,kVK_F17,"\u{F714}",[])
        try require(app.shortcutCapture?.warning != nil,"Single-key warning")
        try await screenshot(app,"shortcut-warning")
        app.openHistory()
        try require(app.shortcutCapture == nil && app.holdID == old,"Leaving settings cancels")
        app.configure()
        try configure(home,kVK_ANSI_L,"l")
        app.cancelShortcutCapture()
        try require(app.holdID == old && defaults.data(forKey:"shortcut") == stored,"Cancel preserves binding")
        app.configure()
        try await Task.sleep(for:.milliseconds(180))
        let outside = NSPoint(x:2,y:2)
        guard let row = (home as? ShortcutCaptureWindow)?.captureRow,
              !row.bounds.contains(row.convert(outside,from:nil)),
              let click = NSEvent.mouseEvent(with:.leftMouseDown,location:outside,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:home.windowNumber,
                    context:nil,eventNumber:0,clickCount:1,pressure:1) else { throw Failure("Capture row geometry") }
        home.sendEvent(click)
        try require(app.shortcutCapture == nil && app.holdID == old,"Click outside cancels capture")
        app.configure()
        home.performClose(nil)
        try require(app.shortcutCapture == nil && app.holdID == old,"Close cancels")
        app.openPreferences()
        app.swapShortcuts()
        try require(app.keys[.press]?.id == old,"Swap preserved binding")
        app.swapShortcuts()
        app.clearShortcut(.hold)
        app.clearShortcut(.press)
        try require(app.keys.isEmpty && defaults.data(forKey:"shortcut") == nil && defaults.data(forKey:"pressShortcut") == nil,"Clear both")
    }

    @MainActor private func exerciseCloud(_ app: DictationApp, _ history: History) async throws {
        guard let dictionary = app.dictionary else { throw Failure("Dictionary") }
        try dictionary.update(nil,value:"  Neovim  ")
        try require((try? Vocabulary(directory:storage).terms) == ["Neovim"],"Saved vocabulary")
        try require((try? dictionary.update(nil,value:"neovim")) == nil,"Duplicate word")
        try require((try? dictionary.update(nil,value:"<term>")) == nil,"Invalid term")
        try require((try? dictionary.update(nil,value:String(repeating:"я",count:32769))) == nil,"Budget")
        try dictionary.update("Neovim",value:"Voice Dictation")
        app.words = dictionary.terms
        defaults.set(true,forKey:"hasKey")
        defer {
            defaults.removeObject(forKey:"hasKey")
            defaults.removeObject(forKey:"offline")
            transport = nil
        }
        let sampleFile = fixtures.appendingPathComponent("word.m4a")
        let bytes = try Data(contentsOf:sampleFile)
        transport = { request in
            guard request.url?.lastPathComponent == "models",request.httpMethod == "GET",request.httpBody == nil else { throw Failure("models request") }
            return (Data(#"{"object":"list","data":[{"id":"gpt-6-luna"},{"id":"gpt-transcribe"},{"id":"unknown"}]}"#.utf8),200)
        }
        app.refreshModels()
        await app.refresh?.value
        try require(app.choices == ["gpt-6-luna"],"Model filter")
        app.setOffline(true)
        app.refreshModels()
        try require(app.refresh == nil,"Offline refresh")
        app.setOffline(false)
        var requests = 0
        var status = 200
        var valid = true
        transport = { request in
            requests += 1
            let body = request.httpBody ?? Data()
            valid = valid && request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions"
                && request.httpMethod == "POST" && body.range(of:bytes) != nil
                && body.range(of:Data("keywords[]".utf8)) != nil && body.range(of:Data("Voice Dictation".utf8)) != nil
                && body.range(of:Data("prompt".utf8)) == nil
            if status == 0 { throw URLError(.timedOut) }
            return (Data(#"{"text":"Synthetic result."}"#.utf8),status)
        }
        sample = "word"
        insertion = nil
        for code in [200,401,429,307,503,0,-1] {
            status = code
            let count = requests
            app.setOffline(code == -1)
            try menu(app,"Начать диктовку")
            try require(count == requests,"No network during capture")
            try menu(app,"Остановить и распознать")
            await app.task?.value
            try require(valid && requests == count + (code == -1 ? 0 : 1),"Single upload and dictionary")
            let row = history.rows.first
            switch code {
            case 200: try require(row?.text == "Synthetic result." && row?.source == "gpt-transcribe","Cloud success")
            case 401,429,307: try require(row?.text == nil,"No fallback for auth/quota/redirect")
            default: try require(row?.text == "Молоко." && row?.source == "Parakeet Ultra","Local fallback")
            }
        }
        app.setOffline(false)
        var reads = 0
        var contextRequests = 0
        var totalRequests = 0
        var matches = true
        insertion = {
            Insertion(hint:{ reads += 1; return CursorHint.prompt(before:"слева",after:"справа") },
                      matches:{ matches },write:{ _ in .skipped })
        }
        transport = { request in
            totalRequests += 1
            if (request.httpBody ?? Data()).range(of:Data("слева".utf8)) != nil { contextRequests += 1 }
            return (Data(#"{"text":"Test."}"#.utf8),200)
        }
        var previews = 0
        previewSample = {
            previews += 1
            return CursorHint.prompt(before:"preview-only",after:"") != nil
        }
        app.pin(true)
        try await Task.sleep(for:.milliseconds(350))
        try require(previews == 0 && !app.dot.hintAvailable,"Context off by default")
        defaults.set(true,forKey:"context")
        app.dot.refreshPreview()
        try await Task.sleep(for:.milliseconds(550))
        try require(app.dot.hintAvailable && previews > 0 && reads == 0 && totalRequests == 0,
                    "Local preview before dictation")
        for (appearance,name) in [(NSAppearance.Name.darkAqua,"dark"),(.aqua,"light")] {
            app.dot.panel.appearance = NSAppearance(named:appearance)
            try await Task.sleep(for:.milliseconds(150))
            try capture(app.dot.panel,"context-" + name)
        }
        app.dot.panel.appearance = nil
        app.setOffline(true)
        try require(!app.dot.hintAvailable,"Local mode clears brackets")
        app.setOffline(false)
        app.pin(false)
        let seen = previews
        try await Task.sleep(for:.milliseconds(350))
        try require(!app.dot.hintAvailable && previews == seen && totalRequests == 0,"Hidden panel cancels checks")
        previewSample = nil
        print("PASS pinned context, both themes, hidden, disabled, no network")
        for scenario in ["default","allowed","moved","safety","offline"] {
            defaults.set(scenario != "default",forKey:"context")
            app.setOffline(scenario == "offline")
            matches = scenario != "moved"
            app.toggle()
            if scenario == "allowed" {
                try await Task.sleep(for:.milliseconds(600))
                try require(!app.dot.hintAvailable && app.dot.phase == .record,"Recording hides context")
                try capture(app.dot.panel,"recording-context")
            }
            app.stop(explicit:scenario != "safety")
            await app.task?.value
        }
        app.setOffline(false)
        app.retry(history.rows[0])
        await app.task?.value
        try require(reads == 1 && contextRequests == 1,"Consent and live original only")
        let long = CursorHint.prompt(before:"x"+String(repeating:"я",count:160),after:String(repeating:"z",count:80)+"🤚")
        try require(long?.contains("‹x") == false && long?.contains("🤚") == false,"UTF16 context bounds")
        defaults.removeObject(forKey:"context")
        insertion = nil
        print("PASS context default, consent, changed target, safety stop, offline, retry, UTF16 limits")
        var options = EditSettings()
        options.enabled = true
        options.fast = true
        options.decide = true
        options.reasoningEffort = .low
        defaults.set(try JSONEncoder().encode(options),forKey:"editing")
        var paths = [String]()
        var score = 0.95
        var editStatus = 200
        var savedFirst = true
        var correctPayload = true
        transport = { request in
            let path = request.url!.lastPathComponent
            paths.append(path)
            if path == "transcriptions" { return (Data(#"{"text":"First original."}"#.utf8),200) }
            let rows = try JSONSerialization.jsonObject(with: Data(contentsOf:self.storage.appendingPathComponent("history.json"))) as? [String:Any]
            savedFirst = savedFirst && (rows?["entries"] as? [[String:Any]])?.first?["text"] as? String == "First original."
            if path == "decisions" {
                let decision = try JSONSerialization.jsonObject(with:request.httpBody!) as? Cloud.JSON
                correctPayload = correctPayload && decision?["reasoning"] == nil
                if score < 0 { try await Task.sleep(for:.seconds(3)) }
                let json = try JSONSerialization.data(withJSONObject:["answers":[["name":"leave_unchanged","type":"predicate","probability":score]]])
                return (json,200)
            }
            let body = try JSONSerialization.jsonObject(with:request.httpBody!) as? [String:Any]
            correctPayload = correctPayload && body?["store"] as? Bool == false && body?["service_tier"] as? String == "fast" && String(decoding:request.httpBody!,as:UTF8.self).contains("First original.")
            correctPayload = correctPayload && (body?["reasoning"] as? [String:String])?["effort"] == options.reasoningEffort?.rawValue
            return (Data(#"{"status":"completed","output":[{"type":"reasoning"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Edited."}]}]}"#.utf8),editStatus)
        }
        for probability in [0.95,0.949,-1.0] {
            paths = []
            score = probability
            app.toggle()
            app.toggle()
            await app.task?.value
            let skip = probability == 0.95
            try require(paths == (skip ? ["transcriptions","decisions"] : ["transcriptions","decisions","responses"]),"Decision path")
            try require(savedFirst && correctPayload && history.rows.first?.result == (skip ? "First original." : "Edited."),"Durable original and edit")
        }
        var latest = history.rows[0]
        latest.manual = "Manual"
        try history.save(latest)
        paths = []
        options.enabled = false
        options.reasoningEffort = .high
        defaults.set(try JSONEncoder().encode(options),forKey:"editing")
        editStatus = 500
        app.retry(latest,editOnly:true)
        await app.task?.value
        try require(paths == ["responses"] && history.rows[0].result == "Manual" && history.rows[0].processed == "Edited.","Failed reprocess preserved text")
        editStatus = 200
        app.retry(latest,editOnly:true)
        await app.task?.value
        try require(history.rows[0].prior?.first?.manual == "Manual" && correctPayload,"Version history")
        if LocalSpeech.boostingReady {
            let scored = await LocalSpeech.shared.scoringRuns
            try require(scored > 0,"CTC vocabulary scoring")
            print("PASS CTC rescoring calls=\(scored)")
        }
        let peaks = try Playback.waveform(history.audio(latest.id))
        try require(peaks.0.count == 40 && Set(peaks.0).count > 1 && peaks.1 > 0,"Waveform")
        try app.playback.select(latest,history.audio(latest.id))
        app.playback.seek(0.5)
        try require(app.playback.fraction == 0.5,"Seek")
        app.playback.toggle()
        try await Task.sleep(for:.milliseconds(180))
        try require(app.playback.playing && app.playback.fraction > 0.5,"Audio playback")
        app.playback.toggle()
        try require(!app.playback.playing,"Pause")
        app.playback.stop()
        defaults.removeObject(forKey:"editing")
        print("PASS durable original, Decisions 0.95/0.949/timeout, edit, manual draft, failed and successful reprocess, 40 peaks, seek")
        try dictionary.update("Voice Dictation",value:nil)
        app.words = dictionary.terms
        print("PASS dictionary CRUD, mock cloud, auth, quota, redirect, 503, timeout, offline. Requests=\(requests)")
    }

    @MainActor private func exercise(_ app: DictationApp, _ history: History) async throws {
        let window = app.home!
        if !AXIsProcessTrusted() { try require(Editor.capture() == nil, "Untrusted AX") }
        try require(app.keys[.hold]?.shortcut == nil && app.detail == .preferences && app.home.isVisible && NSApp.activationPolicy() == .regular, "First run")
        try capture(app.home, "welcome")
        let tempKey = UUID().uuidString
        do {
            try app.vault.save(tempKey)
            defer { try? app.vault.remove() }
            let saved = try app.vault.read()
            try require(saved == tempKey,"Keychain roundtrip")
            try app.vault.remove()
            let deleted = try app.vault.read()
            try require(deleted == nil,"Keychain removal")
            print("PASS random Keychain save/read/remove")
        } catch let error as Failure { throw error }
        catch { print("SKIP isolated Keychain") }
        app.finishIntro()
        try require(app.detail == nil && !app.firstLaunch,"Finish inline introduction")
        app.openPreferences()
        app.candidate = UUID().uuidString
        app.home.performClose(nil)
        try require(!app.home.isVisible && app.candidate.isEmpty, "Close clears unsaved key")
        _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        try require(app.home.isVisible && app.applicationDockMenu(NSApp)?.items.isEmpty == false, "Dock reopen")
        app.openHistory()
        try require(app.detail == nil && !app.dot.panel.isVisible, "History exits preferences")
        app.pin(true)
        try require(app.dot.panel.isVisible && !app.dot.panel.canBecomeKey, "Pinned nonactivating")
        app.dot.main.performClick(nil)
        try require(app.recording != nil, "Start from panel")
        app.dot.main.menu!.performActionForItem(at:app.dot.main.menu!.index(of:app.dot.cancelItem))
        try require(app.active == nil, "Cancel from panel")
        app.pin(false)
        try menu(app, "Удержание · Назначить…")
        try require(app.home === window && app.shortcutCapture?.mode == .hold,"Inline capture")
        try await screenshot(app,"01-setup")
        try configure(window,kVK_ANSI_K,"k")
        app.saveShortcutCapture()
        try require(app.keys[.hold]?.shortcut.code == UInt32(kVK_ANSI_K),"Shortcut K")
        let old = app.holdID
        try await checkShortcutChoices(app)
        try configure(window,kVK_ANSI_J,"j")
        app.saveShortcutCapture()
        try require(app.holdID != old && app.keys[.hold]?.shortcut.code == UInt32(kVK_ANSI_J),"Replace")
        try await screenshot(app,"02-shortcut")
        app.openHistory()
        try await press(old)
        try require(app.active == nil,"Old shortcut")
        print("PASS shortcut replacement and stale event")
        let holdID = app.holdID
        app.swapShortcuts()
        try require(app.keys[.hold] == nil && app.keys[.press]?.id == holdID,"Change mode without rebinding")
        app.swapShortcuts()
        try menu(app,"Нажатие · Назначить…")
        try configure(window,kVK_ANSI_K,"k")
        app.saveShortcutCapture()
        guard let toggleID = app.keys[.press]?.id else { throw Failure("Assign toggle") }
        try await screenshot(app,"toggle-shortcut")
        app.openHistory()
        try require(app.register(app.keys[.hold]!.shortcut,mode:.press) == OSStatus(eventHotKeyExistsErr)
                    && app.keys[.press]?.id == toggleID && app.holdID == holdID,"Reject duplicate without loss")
        app.swapShortcuts()
        try require(app.holdID == toggleID && app.keys[.press]?.id == holdID,"Swap modes")
        app.swapShortcuts()
        try await hold(app)
        try await press(toggleID)
        try require(app.recordingWhileHeld,"Toggle cannot take over held session")
        try await press(.max)
        try await release(app)
        try require(app.active == nil,"Cancel hold with both modes")
        print("PASS assign, move, swap, duplicate protection, isolated hold and toggle")

        pasteboard.clearContents()
        try require(pasteboard.setString("Clipboard sentinel",forType:.string), "Seed private pasteboard")
        try await hold(app)
        try require(app.recording != nil && app.target == nil, "Hotkey start")
        try require(app.dot.panel.frame.size == NSSize(width:68,height:68) && app.dot.panel.contentView?.subviews.count == 1 && app.dot.main.subviews.contains(where:{$0 is CurrentView}), "Compact recording bar")
        let began = ContinuousClock.now
        for frame in 0..<45 {
            try await Task.sleep(until:began.advanced(by:.milliseconds(frame*80)),clock:.continuous)
            try capture(app.dot.panel,String(format:"panel-%03d",frame))
        }
        try capture(app.home,"recording-home")
        try capture(app.dot.panel, "03-recording")
        var start = ProcessInfo.processInfo.systemUptime
        try await release(app)
        try require(app.task != nil && app.actions?.items.first?.isEnabled == false, "Recognition state")
        try capture(app.dot.panel, "04-local")
        try capture(app.dot.panel, "panel-045")
        let frames = Task { @MainActor in
            var frame = 46
            while app.active != nil && frame < 250 {
                try await Task.sleep(for:.milliseconds(80))
                try capture(app.dot.panel,String(format:"panel-%03d",frame))
                frame += 1
            }
            return frame
        }
        try await press(app.holdID)
        let english = try await waitForResult(app, since: start)
        let last = try await frames.value
        for frame in last..<(last+18) {
            try await Task.sleep(for:.milliseconds(80))
            try capture(app.dot.panel,String(format:"panel-%03d",frame))
        }
        let reference = try String(contentsOf: fixtures.appendingPathComponent("source/samples/en/en_US/lessac/medium/sample.txt"), encoding: .utf8)
        try require(english == reference.trimmingCharacters(in: .whitespacesAndNewlines) && history.rows.count == 1, "EN")
        try require(app.dot.phase == .copyReady && !app.dot.copyItem.isHidden &&
                    app.copyID == history.rows.first?.id, "Copy fallback")
        try capture(app.dot.panel, "05-result")
        try require(pasteboard.string(forType:.string) == "Clipboard sentinel", "No automatic clipboard write")
        app.dot.main.performClick(nil)
        try require(pasteboard.string(forType:.string) == english && app.dot.phase == .inserted &&
                    app.active == nil, "Clicked copy writes the exact result, confirms it and does not start recording")
        try capture(app.dot.panel, "06-copy")
        print("PASS menu, busy, exact English, explicit private copy with check")

        // Expiry discards the transient action, not the durable history result.
        guard let firstRow = history.rows.first else { throw Failure("Missing completed history row") }
        app.flash("Synthetic copy notice",result:firstRow,phase:.copyReady)
        try await Task.sleep(for:.milliseconds(8200))
        try require(app.dot.phase == .idle && history.rows.first?.result == english &&
                    pasteboard.string(forType:.string) == english, "Copy notice expires without losing history or writing again")

        let removable = Entry(id:UUID(),date:Date(),text:"Synthetic disposable result")
        try history.save(removable)
        app.flash("Synthetic copy notice",result:removable,phase:.copyReady)
        try require(app.dot.phase == .copyReady && app.copyID == removable.id, "Pending disposable result")
        try app.deleteRecording(removable.id)
        try require(app.dot.phase == .idle && app.copyID == nil &&
                    !history.rows.contains(where: { $0.id == removable.id }), "Deletion immediately dismisses pending Copy")
        app.copyResult()
        try require(pasteboard.string(forType:.string) == english, "Deleted result cannot overwrite the clipboard")

        sample = "ru"
        try await hold(app)
        try require(app.recording != nil, "Held key")
        start = ProcessInfo.processInfo.systemUptime
        try await release(app)
        let russian = try await waitForResult(app, since: start)
        try require(russian.hasPrefix("Радуга"), "RU")
        try capture(app.dot.panel, "07-russian")
        app.expanded = Set(history.rows.map(\.id))
        print("Displays=\(NSScreen.screens.count)")
        app.home.toggleFullScreen(nil)
        try await Task.sleep(for:.milliseconds(1500))
        if app.home.styleMask.contains(.fullScreen) {
            try capture(app.home,"fullscreen")
            print("PASS full screen")
            app.home.toggleFullScreen(nil)
            try await Task.sleep(for:.milliseconds(1500))
        } else { print("SKIP full screen") }
        for (size, appearance, name) in [(NSSize(width:930,height:590), NSAppearance.Name.aqua, "wide"),
                                         (NSSize(width:430,height:550), .darkAqua, "compact")] {
            app.home.appearance = NSAppearance(named: appearance)
            app.home.setContentSize(size)
            app.pane = name == "compact" ? 1 : 0
            try await Task.sleep(for: .milliseconds(350))
            try capture(app.home, name)
        }

        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 100))
        let other = NSTextView()
        field.string = "Купить  сегодня"
        let caret = NSRange(location: 7, length: 0)
        field.setSelectedRange(caret)
        var focus = field
        var writes = 0
        insertion = {
            Insertion(insideText: true, matches: { focus === field && field.selectedRange() == caret }, write: { text in
                writes += 1
                field.insertText(text, replacementRange: field.selectedRange())
                return .confirmed
            })
        }
        defer { insertion = nil }
        let once = insertion!()!
        try require(once.insert("молоко") == .confirmed && once.insert("молоко") == .skipped
                    && field.string == "Купить молоко сегодня" && writes == 1, "Single insertion")
        field.string = "Купить  сегодня"
        field.setSelectedRange(caret)
        let ambiguous = Insertion(matches: { true }, write: { _ in .uncertain })
        try require(ambiguous.insert("x") == .uncertain && ambiguous.insert("x") == .skipped, "Ambiguous")
        sample = "word"
        try menu(app, "Начать диктовку")
        guard let target = app.target else { throw Failure("Target") }
        // Wait until the polling timer observes the change, even during a busy layout pass.
        func waitForInvalidation(_ original: Insertion) async throws {
            for _ in 0..<40 {
                if !original.valid { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw Failure("Target was not invalidated")
        }
        focus = other
        try await waitForInvalidation(target)
        focus = field
        start = ProcessInfo.processInfo.systemUptime
        try menu(app, "Остановить и распознать")
        let word = try await waitForResult(app, since: start)
        try require(writes == 1 && field.string == "Купить  сегодня" && other.string.isEmpty
                    && target.insert(word) == .skipped, "Changed field")
        try capture(app.dot.panel, "08-word")
        let moved = insertion!()!
        field.setSelectedRange(NSRange(location: 2, length: 0))
        moved.validate()
        field.setSelectedRange(caret)
        try require(moved.insert(word) == .skipped, "Moved caret")
        try require(insertion!()!.insert(russian + " <unk>") == .skipped, "Unknown token")
        let editor = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 430, height: 96),
                              styleMask: [.titled], backing: .buffered, defer: false)
        editor.isReleasedWhenClosed = false
        editor.title = "Voice Dictation · тестовое поле AppKit"
        editor.contentView = field
        field.textContainerInset = NSSize(width: 20, height: 27)
        field.font = .systemFont(ofSize: 24)
        field.backgroundColor = NSColor(red: 0.15, green: 0.10, blue: 0.22, alpha: 1)
        field.textColor = .white
        editor.center()
        editor.orderFrontRegardless()
        defer { editor.close() }
        field.setSelectedRange(caret)
        try capture(editor, "10-field-before")
        try menu(app, "Одно слово внутри текста — со строчной и без точки")
        try await hold(app)
        try require(field.string == "Купить  сегодня" && writes == 1, "No write while held")
        start = ProcessInfo.processInfo.systemUptime
        try await release(app)
        let raw = try await waitForResult(app, since: start)
        try require(raw == word && field.string == "Купить молоко сегодня" && writes == 2,
                    "Local word from Parakeet inside isolated field")
        try capture(editor, "11-field-after")
        try require(app.dot.phase == .inserted,"Confirmed insertion phase")
        try await Task.sleep(for:.milliseconds(550))
        try capture(app.dot.panel,"confirmed")
        let originalInsertion = insertion
        insertion = { Insertion(matches:{true},write:{ _ in .uncertain }) }
        try await hold(app)
        try await release(app)
        await app.task?.value
        try require(app.dot.phase == .notice && app.copyID != nil &&
                    app.dot.status == InsertionIssue.verification.description, "Unverified is not an error")
        try await Task.sleep(for:.milliseconds(550))
        try capture(app.dot.panel,"unconfirmed")
        insertion = originalInsertion
        print("PASS confirmed and unconfirmed insertion feedback")
        print("PASS Parakeet to isolated NSTextView, preserved raw transcript")
        print("PASS NSTextView literal, uncertain, switch and return, caret")

        try await hold(app)
        guard let id = app.active?.id, app.escape != nil else { throw Failure("Esc registration") }
        try await press(.max)
        try require(app.active == nil && !FileManager.default.fileExists(atPath: history.audio(id).path), "Esc")
        try capture(app.dot.panel, "09-cancel")
        try menu(app, "Начать диктовку")
        let manual = app.active?.id
        try await changeKey(app.holdID,down:false)
        try await press(app.holdID)
        try require(app.active?.id == manual && app.recording != nil && !app.recordingWhileHeld,"Stale release must not stop manual recording")
        print("PASS push-to-talk, repeat ignored, release after Esc, independent click recording")
        try menu(app, "Остановить и распознать")
        guard let pending = app.task else { throw Failure("Pending") }
        try menu(app, "Отменить диктовку")
        await pending.value
        try require(history.rows.first?.text == nil && writes == 2 && app.active == nil, "Late write")
        print("PASS Esc discard, cancel after stop, no late write")
        try require(defaults.bool(forKey:"replaceSelection"),"Replacement enabled by default")
        let sentence = "До 🙂 слова после"
        let selection = (sentence as NSString).range(of:"🙂 слова")
        field.string = sentence
        field.setSelectedRange(selection)
        insertion = {
            let range = field.selectedRange()
            guard Editor.safeRange(CFRange(location:range.location,length:range.length),
                    length:field.string.utf16.count,allowReplacement:app.defaults.bool(forKey:"replaceSelection")) else { return nil }
            return Insertion(matches: { focus === field && field.selectedRange() == range }, write: { text in
                writes += 1
                field.insertText(text, replacementRange:range)
                return .confirmed
            })
        }
        defaults.set(false,forKey:"replaceSelection")
        try require(insertion?() == nil,"Replacement disabled")
        defaults.set(true,forKey:"replaceSelection")
        try await hold(app)
        guard let selectedTarget = app.target else { throw Failure("Selection capture") }
        field.setSelectedRange(NSRange(location:selection.location,length:2))
        try await waitForInvalidation(selectedTarget)
        field.setSelectedRange(selection)
        try await release(app)
        await app.task?.value
        try require(writes == 2 && field.string == sentence,"Changed selection and return")
        try await hold(app)
        try require(field.string == sentence && writes == 2,"Selection intact until release")
        try capture(editor,"12-selected")
        try await release(app)
        await app.task?.value
        try require(field.string == "До " + word + " после" && writes == 3,"Replace only the selected UTF-16 range")
        try capture(editor,"13-replaced")
        print("PASS held key replaces unchanged selection once, skips changed selection and opt-out")
        insertion = nil
        try await changeKey(toggleID,down:true)
        try await changeKey(toggleID,down:true)
        try await changeKey(toggleID,down:false)
        try require(app.recordingByPress && app.task == nil,"Toggle ignores repeat and release")
        try await press(holdID)
        try require(app.recordingByPress,"Hold cannot stop toggle")
        try await press(toggleID)
        await app.task?.value
        try require(app.active == nil && history.rows.first?.text == "Молоко.","Second press transcribes")
        try await press(toggleID)
        try await press(.max)
        try require(app.active == nil,"Toggle cancel")
        print("PASS toggle press/release, repeat ignored, independent keys, stop, Parakeet, Esc")
        try await exerciseCloud(app,history)
        let stats = Statistics(history.rows)
        try require(stats.count == history.rows.count && stats.total > 0 && stats.edited >= 2 && stats.topModel == "gpt-6-luna","Stats")
        try require(Statistics.times(Array(1...10)).hasPrefix("6 / 9") && Statistics.times([1]).contains("—"),"P90")
        try app.diagnostics?.export(to:output.appendingPathComponent("report.zip"))
        let home = app.home!
        app.secondary = 2
        app.pane = 2
        app.draft = "Neovim"
        for (size,suffix) in [(NSSize(width:1120,height:685),""),(NSSize(width:375,height:445),"-compact")] {
            home.setContentSize(size)
            try menu(app,"Статистика")
            try await Task.sleep(for:.milliseconds(320))
            try require(app.detail == .statistics && app.home === home && home.isVisible,"Inline statistics")
            try capture(home,"statistics"+suffix)
            app.openPreferences()
            try await Task.sleep(for:.milliseconds(320))
            try require(app.detail == .preferences && app.home === home && home.isVisible,"Inline preferences")
            try capture(home,"settings"+suffix)
            app.candidate = UUID().uuidString
            app.statistics()
            try require(app.candidate.isEmpty,"No key draft after switching")
            app.showDetail(nil)
            try require(app.secondary == 2 && app.pane == 2 && app.draft == "Neovim","Restore vocabulary")
        }
        app.draft = ""
        app.pane = 1
        print("PASS inline settings and statistics, wide and compact, draft and navigation")
        app.message = ""
        Language.russian = false
        app.home.setContentSize(NSSize(width:930,height:590))
        app.home.appearance = NSAppearance(named:.aqua)
        app.secondary = 1
        app.expanded = [history.rows[0].id]
        try await Task.sleep(for:.milliseconds(500))
        try capture(app.home,"english")
        Language.russian = true
        app.rebuildMenu()
        print("PASS statistics, P90, ZIP export, English view")
        denied = true
        final class AlertCheck: @unchecked Sendable { var visible = false }
        let alert = AlertCheck()
        let closer = Timer(timeInterval: 0.3, repeats: false) { _ in
            alert.visible = NSApp.modalWindow != nil
            NSApp.abortModal()
        }
        RunLoop.main.add(closer, forMode: .modalPanel)
        try menu(app, "Начать диктовку")
        try require(alert.visible && app.active == nil, "Denied microphone")
        print("PASS simulated microphone denial")
    }
}
