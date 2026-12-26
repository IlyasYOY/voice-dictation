import SwiftUI

private final class RecordingLight: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width:8,height:8) }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect:NSRect) {
        let path = NSBezierPath(ovalIn:bounds.insetBy(dx:0.75,dy:0.75))
        NSColor.systemRed.setFill()
        path.fill()
        NSColor.windowBackgroundColor.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}

enum QuickSection: String, CaseIterable {
    case history, settings, statistics

    var title: String {
        switch self {
        case .history: return tr("История","History")
        case .settings: return tr("Настройки","Settings")
        case .statistics: return tr("Статистика","Statistics")
        }
    }
}

private final class QuickHost: NSHostingView<QuickContent> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Switching sections or changing the available settings invalidates the ideal size.
    // Resize after layout, keeping the panel attached to the status item.
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        guard window?.isVisible == true else { return }
        DispatchQueue.main.async { [weak self] in self?.fitPanel() }
    }

    func fitPanel() {
        guard let window else { return }
        let frame = QuickPanel.frame(anchor:rootView.anchor,visible:rootView.visible,height:intrinsicContentSize.height)
        if window.frame != frame { window.setFrame(frame,display:true) }
    }
}

final class QuickPanel: NSObject {
    private weak var app: DictationApp?
    private(set) var item: NSStatusItem?
    private(set) var panel: FloatingBar?
    private let light = RecordingLight()
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    var enabled: Bool { app?.defaults.bool(forKey:"showMenuIcon") == true }
    var indicatingRecording: Bool { item != nil && !light.isHidden }
    var section: QuickSection {
        get { QuickSection(rawValue:app?.defaults.string(forKey:"quickSection") ?? "") ?? .history }
        set {
            app?.defaults.set(newValue.rawValue,forKey:"quickSection")
            app?.objectWillChange.send()
        }
    }

    func connect(_ app: DictationApp) {
        self.app = app
        if enabled { install() }
        NotificationCenter.default.addObserver(self,selector:#selector(hide),
            name:NSApplication.didChangeScreenParametersNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(hide),
            name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
    }
    func setEnabled(_ value: Bool) {
        app?.defaults.set(value,forKey:"showMenuIcon")
        if value { install() } else { remove() }
        app?.objectWillChange.send()
    }
    private func install() {
        guard item == nil else { return }
        let status = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        item = status
        guard let button = status.button else { return }
        let image = NSImage(size:NSSize(width:20,height:20),flipped:true) { rect in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            SoftCurrent.paint(c,size:rect.width,template:true)
            return true
        }
        image.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(toggle)
        button.setAccessibilityIdentifier("voice-dictation-status")
        light.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(light)
        NSLayoutConstraint.activate([
            light.centerXAnchor.constraint(equalTo:button.centerXAnchor,constant:6),
            light.centerYAnchor.constraint(equalTo:button.centerYAnchor,constant:-6)
        ])
        setRecording(app?.recording != nil)
    }
    func setRecording(_ recording: Bool) {
        guard let button = item?.button else { return }
        light.isHidden = !recording
        let title = recording ? tr("Voice Dictation · Запись","Voice Dictation · Recording") : "Voice Dictation"
        button.setAccessibilityLabel(title)
        button.toolTip = title
    }
    func remove() {
        hide()
        light.removeFromSuperview()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        panel = nil
    }
    static func frame(anchor:NSRect,visible:NSRect,height:CGFloat) -> NSRect {
        let width = min(328,visible.width-16)
        let height = min(ceil(height),visible.height-16)
        let x = min(max(anchor.midX-width/2,visible.minX+8),visible.maxX-width-8)
        return NSRect(x:x.rounded(),y:max(visible.minY+8,min(anchor.minY,visible.maxY)-height-5),width:width,height:height)
    }
    @objc func toggle() {
        if panel?.isVisible == true { hide(); return }
        guard let app, let button = item?.button, let window = button.window else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds,to:nil))
        guard let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSPoint(x:anchor.midX,y:anchor.midY)) }) ?? window.screen else { return }
        let content = QuickContent(app:app,anchor:anchor,visible:screen.visibleFrame)
        if panel == nil {
            let bar = FloatingBar(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
            bar.isOpaque = false
            bar.backgroundColor = .clear
            bar.hasShadow = true
            bar.hidesOnDeactivate = false
            bar.level = .floating
            bar.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
            panel = bar
        }
        let host = QuickHost(rootView:content)
        host.sizingOptions = [.intrinsicContentSize]
        panel?.contentView = host
        host.fitPanel()
        panel?.orderFrontRegardless()
        button.highlight(true)
        let clicks:NSEvent.EventTypeMask = [.leftMouseDown,.rightMouseDown,.otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching:clicks) { [weak self] event in
            if let self, event.window !== self.panel, event.window !== self.item?.button?.window,
               event.window?.level != .popUpMenu { self.dismissFromOutside(event) }
            return event
        }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching:clicks) { [weak self] event in
            self?.dismissFromOutside(event)
        }
    }

    private func dismissFromOutside(_ event:NSEvent) {
        // macOS may deliver the status item's mouse-down via the menu bar host.
        // Leave the entire click to the button, whose action runs on mouse-up.
        if event.type == .leftMouseDown, let button = item?.button, let window = button.window {
            let frame = window.convertToScreen(button.convert(button.bounds,to:nil))
            let point = event.window?.convertPoint(toScreen:event.locationInWindow) ?? event.locationInWindow
            if frame.contains(point) { return }
        }
        hide()
    }
    @objc func hide() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        panel?.orderOut(nil)
        item?.button?.highlight(false)
    }
}

struct EditingControls: View {
    @ObservedObject var app: DictationApp
    var body: some View {
        Toggle(tr("Обработка текста","Edit transcript"),isOn:app.editBinding(\.enabled))
            .accessibilityIdentifier("edit-enabled")
        Toggle(tr("Только при необходимости","Only when needed"),isOn:app.editBinding(\.decide))
            .accessibilityIdentifier("edit-decide").disabled(!app.editOptions.enabled)
        HStack {
            Text(tr("Модель","Model"))
            Spacer()
            Picker(tr("Модель","Model"),selection:app.editBinding(\.model)) {
                ForEach(app.choices,id:\.self) { Text($0).tag($0) }
                if !app.choices.contains(app.editOptions.model) {
                    Text(app.editOptions.model+tr(" · нет в списке"," · unavailable")).tag(app.editOptions.model)
                }
            }.labelsHidden().frame(maxWidth:175,alignment:.trailing).accessibilityIdentifier("edit-model")
        }
        if !app.editOptions.reasoningLevels.isEmpty {
            HStack {
                Text(tr("Уровень reasoning","Reasoning effort"))
                Spacer()
                Picker(tr("Уровень reasoning","Reasoning effort"),selection:app.editBinding(\.reasoningEffort)) {
                    Text(tr("По умолчанию модели","Model default")).tag(nil as ReasoningEffort?)
                    ForEach(app.editOptions.reasoningLevels,id:\.self) { level in
                        Text(level.label).tag(Optional(level))
                    }
                }.labelsHidden().frame(maxWidth:175,alignment:.trailing).accessibilityIdentifier("edit-reasoning")
            }
        }
        if app.editOptions.model == "gpt-6-luna" {
            Toggle(tr("Быстрый режим Luna · дороже","Luna fast mode · higher cost"),isOn:app.editBinding(\.fast))
                .accessibilityIdentifier("edit-fast").disabled(!app.editOptions.enabled)
        }
    }
}

private struct PanelSwitch: ToggleStyle {
    func makeBody(configuration:Configuration) -> some View {
        Toggle(isOn:configuration.$isOn) {
            configuration.label.frame(maxWidth:.infinity,alignment:.leading)
        }.toggleStyle(.switch)
    }
}

private struct QuickContent: View {
    @ObservedObject var app: DictationApp
    let anchor: NSRect
    let visible: NSRect
    @Environment(\.colorScheme) var colors
    private var recording: Bool { app.recording != nil }
    private var busy: Bool { app.active != nil && !recording }
    private var unavailable: Bool { busy || app.setup != nil || app.requestingMic || app.unsaved != nil }
    private var accent: Color { colors == .dark ? Color(red:0.79,green:0.69,blue:1) : Color(red:0.43,green:0.26,blue:0.72) }
    private var source: String {
        if app.dot.phase == .local && busy { return "Parakeet Ultra" }
        return app.useCloud ? "OpenAI · gpt-transcribe" : LocalSpeech.installed ? "Parakeet Ultra" : tr("Нужна модель Parakeet","Parakeet required")
    }
    var body: some View {
        ViewThatFits(in:.vertical) {
            content(spacing:12)
            content(spacing:5)
            ScrollView { content(spacing:5) }
        }
        .frame(width:min(328,visible.width-16))
        .tint(accent)
        .environment(\.controlActiveState,.key)
        .background(colors == .dark ? Color(red:0.14,green:0.12,blue:0.18) : Color(red:0.985,green:0.978,blue:1))
        .clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(Color.primary.opacity(0.13)))
    }
    private func content(spacing:CGFloat) -> some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                let openTitle = tr("Открыть Voice Dictation","Open Voice Dictation")
                Button(action:app.openMain) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:36,height:36)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help(openTitle)
                    .accessibilityLabel(openTitle).accessibilityIdentifier("quick-open")
                VStack(alignment:.leading,spacing:2) {
                    Text("Voice Dictation").font(.headline)
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(.bottom,14)
            HStack(spacing:8) {
                Button(action:app.toggle) {
                    HStack {
                        Image(systemName:recording ? "stop.fill" : busy ? "ellipsis" : "mic.fill")
                        Text(recording ? tr("Остановить","Stop") : busy ? tr("Обработка…","Processing…") : tr("Начать диктовку","Start dictation"))
                        if recording { Text(String(format:"%02d:%02d",app.elapsedSeconds/60,app.elapsedSeconds%60)).monospacedDigit() }
                    }.fontWeight(.medium).frame(maxWidth:.infinity).frame(height:34)
                        .foregroundStyle(.white)
                        .background(recording ? Color(red:0.77,green:0.15,blue:0.22) : Color(red:0.43,green:0.26,blue:0.72),
                                    in:RoundedRectangle(cornerRadius:9))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).opacity(unavailable ? 0.6 : 1)
                .disabled(unavailable)
                .accessibilityIdentifier("quick-record")
                if app.active != nil {
                    Button(action:app.cancel) { Image(systemName:"xmark").frame(width:20,height:30) }
                        .accessibilityLabel(tr("Отменить диктовку","Cancel dictation")).accessibilityIdentifier("quick-cancel")
                }
            }.padding(.bottom,12)
            sections
            switch app.quick.section {
            case .history:
                history(spacing:spacing)
                link(tr("Вся история","Full history"),action:app.openHistory)
            case .settings:
                settings(spacing:spacing)
                link(tr("Все настройки…","All settings…"),shortcut:"⌘,",action:app.openPreferences)
            case .statistics:
                QuickStatistics(rows:app.history?.rows ?? [],spacing:spacing)
                link(tr("Вся статистика","Full statistics"),action:app.statistics)
            }
            Divider().padding(.vertical,8)
            command("power",tr("Завершить","Quit"),"⌘Q") { NSApp.terminate(nil) }
        }
        .padding(16)
    }
    private var sections: some View {
        let selection = app.quick.section
        let highlight = colors == .dark ? Color.white.opacity(0.19) : Color(nsColor:.controlBackgroundColor)
        return HStack(spacing:2) {
            ForEach(QuickSection.allCases,id:\.self) { section in
                let selected = selection == section
                Button { app.quick.section = section } label: {
                    Text(section.title).font(.callout).fontWeight(selected ? .semibold : .regular)
                        .frame(maxWidth:.infinity,minHeight:25)
                        .background(selected ? highlight : .clear,in:RoundedRectangle(cornerRadius:6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("quick-section-" + section.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.padding(3).background(Color.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
    }
    private func history(spacing:CGFloat) -> some View {
        let rows = (app.history?.rows ?? []).prefix(3)
        return VStack(alignment:.leading,spacing:spacing/2) {
            if rows.isEmpty {
                Text(app.history == nil ? tr("История недоступна","History unavailable") : tr("Пока нет записей","No recordings yet"))
                    .foregroundStyle(.secondary).accessibilityIdentifier("quick-empty")
            }
            ForEach(rows) { entry in
                let time = entry.date.formatted(date:.omitted,time:.shortened)
                let text = entry.result ?? ""
                let preview = String(text.drop(while: { $0.isWhitespace }).prefix(160).prefix(while: { !$0.isNewline }))
                HStack(spacing:8) {
                    VStack(alignment:.leading,spacing:2) {
                        Text(time).font(.caption).foregroundStyle(.secondary)
                        if preview.isEmpty {
                            Text(entry.statusTitle ?? tr("Аудио без текста","Audio without text")).foregroundStyle(.secondary)
                        } else {
                            Text(verbatim:preview).lineLimit(1)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if !preview.isEmpty {
                        let copy = tr("Скопировать текст","Copy text")
                        Button { app.copy(text,showCheck:true) } label: {
                            Image(systemName:"doc.on.doc").frame(width:26,height:28).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(accent).help(copy)
                            .accessibilityLabel(copy + " · " + time)
                            .accessibilityIdentifier("quick-copy-" + entry.id.uuidString)
                    }
                }
                Divider()
            }
        }.padding(.vertical,spacing).padding(.horizontal,2)
    }
    private func settings(spacing:CGFloat) -> some View {
        VStack(alignment:.leading,spacing:spacing) {
            Toggle(tr("Только на Mac","On this Mac only"),isOn:app.offlineBinding)
                .accessibilityIdentifier("quick-offline").disabled(!app.canChangeRecognition)
            if !app.useCloud && !LocalSpeech.installed {
                Button(tr("Загрузить Parakeet в настройках…","Get Parakeet in Settings…"),action:app.openPreferences)
                    .buttonStyle(.link)
            } else if !app.hasKey && !app.offline {
                Button(tr("Добавить ключ OpenAI…","Add OpenAI key…"),action:app.openPreferences)
                    .buttonStyle(.link)
            }
            Divider()
            EditingControls(app:app).disabled(!app.useCloud || !app.canChangeRecognition)
            Divider()
            Toggle(tr("Закрепить панель диктовки","Pin dictation panel"),isOn:Binding(get:{app.dot.pinned},set:app.pin))
                .accessibilityIdentifier("quick-pin")
        }.toggleStyle(PanelSwitch()).controlSize(.small).font(.body).padding(.vertical,spacing).padding(.horizontal,2)
    }
    private func link(_ title:String, shortcut:String? = nil, action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack {
                Text(title)
                Spacer()
                if let shortcut { Text(shortcut).foregroundStyle(.secondary) }
                else { Image(systemName:"arrow.up.right").font(.caption) }
            }.frame(height:24).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(accent).padding(.horizontal,2)
    }
    private func command(_ image:String,_ title:String,_ shortcut:String = "",action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack {
                Image(systemName:image).frame(width:20).foregroundStyle(.secondary)
                Text(title)
                Spacer()
                Text(shortcut).foregroundStyle(.secondary)
            }.frame(height:26).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct QuickStatistics: View {
    let rows: [Entry]
    let spacing: CGFloat
    var body: some View {
        let stats = Statistics(rows)
        VStack(alignment:.leading,spacing:spacing) {
            Text(tr("Последние 100 записей","Latest 100 recordings")).font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("quick-summary")
            metric(tr("Всего","Saved"),stats.count)
            metric(tr("Распознано","Transcribed"),stats.recognized)
            metric(tr("Обработано","Edited"),stats.edited)
            Divider()
            metric(tr("Слов в оригиналах","Original words"),stats.total)
        }.monospacedDigit().padding(.vertical,spacing).padding(.horizontal,2)
    }
    private func metric(_ label:String,_ value:Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value.formatted()).fontWeight(.semibold)
        }.accessibilityElement(children:.combine)
    }
}
