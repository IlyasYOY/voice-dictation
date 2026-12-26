import AppKit

final class FloatingBar: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class FloatingMarkButton: NSButton {
    var moved: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) {
        guard let window else {return}
        let origin = window.frame.origin
        let start = window.convertPoint(toScreen:event.locationInWindow)
        var dragging = false
        while let next = window.nextEvent(matching:[.leftMouseDragged,.leftMouseUp]) {
            let point = window.convertPoint(toScreen:next.locationInWindow)
            let dx = point.x-start.x,dy = point.y-start.y
            if hypot(dx,dy) > 4 {dragging = true}
            if dragging { window.setFrameOrigin(NSPoint(x:origin.x+dx,y:origin.y+dy)) }
            if next.type == .leftMouseUp {
                if dragging { moved?() }
                else { performClick(nil) }
                return
            }
        }
    }
}

final class DotPanel: NSObject {
    static let side:CGFloat = 68
    let panel = FloatingBar(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    let main = FloatingMarkButton()
    private(set) var status = ""
    private(set) var copyItem: NSMenuItem!
    private(set) var cancelItem: NSMenuItem!
    private var animation: Timer?
    private let preview = CursorPreview()
    private(set) var hintAvailable = false
    private(set) var frame = CurrentFrame()
    weak var homeMark:CurrentView?
    let mark = CurrentView()
    private var lastTime = ProcessInfo.processInfo.systemUptime
    private weak var app:DictationApp?
    private var defaults: UserDefaults?
    private var display: NSScreen?
    private(set) var phase: Phase = .idle
    var pinned: Bool { defaults?.bool(forKey:"pinned") == true }
    override init() {
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        panel.setContentSize(NSSize(width:Self.side,height:Self.side))
        panel.hasShadow = false
        main.title = ""
        main.isBordered = false
        main.imagePosition = .imageOnly
        main.setButtonType(.momentaryChange)
        main.moved = { [weak self] in self?.savePosition() }
        let container = NSView(frame:NSRect(x:0,y:0,width:Self.side,height:Self.side))
        main.frame = container.bounds
        container.addSubview(main)
        panel.contentView = container
        NotificationCenter.default.addObserver(self,selector:#selector(position),name:NSApplication.didChangeScreenParametersNotification,object:nil)
    }
    func connect(_ app: DictationApp) {
        defaults = app.defaults
        self.app = app
        mark.owner = self
        main.addSubview(mark)
        mark.frame = main.bounds
        mark.autoresizingMask = [.width,.height]
        let timer = Timer(timeInterval:1.0/30,repeats:true) { [weak self] _ in self?.tick() }
        animation = timer
        RunLoop.main.add(timer,forMode:.common)
        let actions = NSMenu()
        actions.addItem(app.item(tr("История","History"),#selector(DictationApp.openHistory)))
        copyItem = app.item(tr("Скопировать","Copy"),#selector(DictationApp.copyResult))
        cancelItem = app.item(tr("Отменить диктовку","Cancel dictation"),#selector(DictationApp.cancel))
        actions.addItem(copyItem)
        actions.addItem(cancelItem)
        main.menu = actions
        main.target = app
        main.action = #selector(DictationApp.panelAction)
        hide()
    }
    private func savePosition() {
        guard let screen = panel.screen else { return }
        display = screen
        let frame = screen.visibleFrame
        defaults?.set((panel.frame.midX-frame.minX)/frame.width,forKey:"panelX")
        defaults?.set((panel.frame.minY-frame.minY)/frame.height,forKey:"panelY")
        position()
    }
    @objc func position() {
        let screens = NSScreen.screens
        let selected = display.flatMap { screens.contains($0) ? $0 : nil } ?? screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let frame = selected?.visibleFrame else { return }
        display = selected
        let x = frame.minX + (defaults?.object(forKey:"panelX") as? Double ?? 0.5)*frame.width - panel.frame.width/2
        let y = frame.minY + (defaults?.object(forKey:"panelY") as? Double ?? 20/frame.height)*frame.height
        panel.setFrameOrigin(NSPoint(x:max(frame.minX,min(x,frame.maxX-panel.frame.width)),y:max(frame.minY,min(y,frame.maxY-panel.frame.height))))
    }
    private var canPreview: Bool {
        guard let app else { return false }
        return phase == .idle && panel.isVisible && pinned && app.canChangeRecognition &&
            app.useCloud && app.defaults.bool(forKey:"context")
    }
    private func indicateContext(_ available:Bool) {
        guard hintAvailable != available else {return}
        hintAvailable = available
        main.setAccessibilityHelp(available ? tr("Контекст доступен","Context available") : status)
        mark.needsDisplay = true
    }
    func stopPreview() {
        preview.stop()
        indicateContext(false)
    }
    func refreshPreview() {
        stopPreview()
        guard canPreview, let app else {return}
        if let mock = app.check?.previewSample {
            preview.start(pid:nil) { [weak self] in
                guard let self, self.canPreview else {return}
                self.indicateContext(mock())
            }
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication, let bundle = front.bundleIdentifier,
              EditorPolicy.native.contains(bundle) || bundle == "com.google.Chrome",
              app.check == nil || app.check?.previewFixture?() == true,
              AXIsProcessTrusted() else {return}
        let pid = front.processIdentifier
        preview.start(pid:pid) { [weak self,weak app] in
            guard let self, let app, self.canPreview,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  app.check == nil || app.check?.previewFixture?() == true else {
                self?.indicateContext(false)
                return
            }
            let mode = app.insertionMode
            let field = Editor.capture(mode:mode,forContext:true)
            let available = field?.pid == pid && field?.hint() != nil &&
                field?.matches(Editor.capture(mode:mode,forContext:true)) == true
            self.indicateContext(available)
        }
    }
    private func tick() {
        guard panel.isVisible || homeMark?.window?.isVisible == true else { return }
        // Read the clock after the snapshot so a concurrent publication cannot
        // look like a future measurement and silence one frame.
        let levels = app?.recording?.levels() ?? VoiceLevels()
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now-lastTime
        lastTime = now
        frame.advanceDisplay(dt:dt,now:now,levels:levels,reduced:NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        homeMark?.needsDisplay = true
        mark.needsDisplay = true
    }
    func show(_ text: String, result: String? = nil, recording: Bool = false, state: Phase = .notice) {
        stopPreview()
        phase = recording ? .record : state
        if recording || !panel.isVisible { display = nil }
        frame.state = phase
        status = text
        position()
        let action = recording ? tr("Остановить и распознать","Stop and transcribe") :
            phase.processing ? tr("Открыть Voice Dictation","Open Voice Dictation") :
            phase == .error ? tr("История","History") :
            phase == .copyReady ? tr("Скопировать текст","Copy text") : tr("Начать диктовку","Start dictation")
        main.setAccessibilityLabel(action)
        main.setAccessibilityHelp(text)
        mark.needsDisplay = true
        cancelItem.isHidden = !(recording || phase.processing)
        copyItem.isHidden = result == nil
        panel.orderFrontRegardless()
        if phase == .idle {refreshPreview()}
    }
    func hide() {
        stopPreview()
        phase = .idle
        frame.state = .idle
        status = ""
        if pinned { show(tr("Диктовка","Dictation"),state:.idle) }
        else { panel.orderOut(nil) }
    }
}
