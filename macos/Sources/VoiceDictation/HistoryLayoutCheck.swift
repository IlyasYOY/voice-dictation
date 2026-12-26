import AppKit
import SwiftUI

// Offscreen, synthetic self-test. Keep the actual button action and the process-private pasteboard.
final class HistoryProbe {
    weak var card: NSView?
    var press: (() -> Void)?
    var version: Binding<Int?>?
    struct Marker: NSViewRepresentable {
        let probe: HistoryProbe
        let version: Binding<Int?>
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            probe.card = view
            probe.version = version
            return view
        }
        func updateNSView(_ view: NSView, context: Context) {}
    }
    struct CopyStyle: PrimitiveButtonStyle {
        let probe: HistoryProbe
        func makeBody(configuration: Configuration) -> some View {
            probe.press = { configuration.trigger() }
            return Button(configuration)
        }
    }
}

@MainActor func checkHistoryLayout() throws {
    _ = NSApplication.shared
    let tmp = FileManager.default.temporaryDirectory
    let check = try UICheck(fixtures:tmp, output:tmp, id:UUID(), restart:false)
    let probe = HistoryProbe()
    check.historyProbe = probe
    defer {
        probe.press = nil
        probe.version = nil
        check.pasteboard.releaseGlobally()
        check.defaults.removePersistentDomain(forName:check.suite)
        try? FileManager.default.removeItem(at:check.output)
    }
    // A split saved by an older version must not affect the fixed pane.
    check.defaults.set(0.32,forKey:"dictationFraction")
    let app = DictationApp(check:check)
    app.dot.panel.alphaValue = 0
    app.dot.connect(app)
    let store = try History(location:check.storage)
    app.history = store
    let edits = String(repeating:"A long synthetic sentence that wraps onto several lines. Текст 🦋 для проверки. ", count:18) + "\n"
    let row = Entry(id:UUID(), date:Date(), text:"Original synthetic text", manual:edits)
    try store.save(row)
    app.pane = 1
    app.expanded.insert(row.id)
    app.rebuildMenu()
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:460,height:480), styleMask:.borderless, backing:.buffered, defer:false)
    let host = NSHostingView(rootView:Home(app:app))
    host.sizingOptions = []
    window.contentView = host
    func settle(_ time:TimeInterval = 0.2) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until:Date().addingTimeInterval(time))
        host.layoutSubtreeIfNeeded()
    }
    func editor(_ root:NSView) -> NSTextView? {
        if let text = root as? NSTextView, text.string == edits { return text }
        for child in root.subviews { if let found = editor(child) { return found } }
        return nil
    }
    struct Layout: Equatable {
        let field: NSSize
        let card: NSSize
        let list: NSPoint
        let selection: NSRange
    }
    func measure(_ stage:String) -> Layout {
        guard let card = probe.card, let scroll = card.enclosingScrollView, let view = editor(host),
              let manager = view.layoutManager, let box = view.textContainer else {
            preconditionFailure("Missing expanded card, list or editor at \(stage)")
        }
        manager.ensureLayout(for:box)
        precondition(manager.extraLineFragmentRect.height > 0, "Missing final insertion line")
        let bottom = max(manager.usedRect(for:box).maxY, manager.extraLineFragmentRect.maxY)
        let layout = Layout(field:view.frame.size, card:card.frame.size, list:scroll.contentView.bounds.origin,
                            selection:view.selectedRange())
        print("History \(stage) \(layout) textBottom=\(bottom)")
        fflush(stdout)
        precondition(view.enclosingScrollView === scroll && card.frame.height > view.frame.height)
        precondition(view.frame.height >= bottom + 2 * view.textContainerInset.height - 1)
        return layout
    }
    func verifyCopy(_ source:String, expected:String, action:() -> Void) {
        let before = measure(source + " before")
        check.pasteboard.clearContents()
        action()
        settle()
        precondition(check.pasteboard.string(forType:.string) == expected && app.dot.phase == .notice)
        let revision = check.pasteboard.changeCount
        precondition(measure(source + " during") == before)
        settle(3.5)
        precondition(app.dot.phase == .idle && check.pasteboard.changeCount == revision)
        precondition(measure(source + " after") == before)
    }
    settle()
    guard let field = editor(host), let scroll = probe.card?.enclosingScrollView else {
        preconditionFailure("Missing expanded history editor")
    }
    // AppKit may reserve space for the outer scrollbar on a later layout pass.
    // Establish the baseline only once the viewport and its contents agree across passes.
    func settleLayout() {
        func sizes() -> [NSSize] {
            [scroll.contentView.bounds.size, probe.card?.frame.size ?? .zero, field.frame.size]
        }
        var previous = sizes()
        var stable = 0
        for _ in 0..<20 {
            settle(0.1)
            let current = sizes()
            stable = current == previous ? stable + 1 : 0
            if stable == 3 { return }
            previous = current
        }
        preconditionFailure("History layout did not stabilize")
    }
    settleLayout()
    let opened = measure("opened")
    window.makeFirstResponder(field)
    field.setSelectedRange(NSRange(location:3,length:6))
    scroll.contentView.scroll(to:NSPoint(x:0,y:32))
    scroll.reflectScrolledClipView(scroll.contentView)
    settle()
    let narrow = measure("narrow")
    precondition(narrow.field == opened.field && narrow.card == opened.card)
    precondition(narrow.list.y > 0 && narrow.selection.length == 6)
    guard let press = probe.press else { preconditionFailure("Missing card Copy") }
    verifyCopy("card", expected:edits, action:press)
    let menu = app.actions?.items.compactMap { $0.submenu }.flatMap { $0.items }.compactMap { $0.submenu }.first
    guard let menu, let index = menu.items.firstIndex(where:{ $0.title == tr("Скопировать текст","Copy text") }) else {
        preconditionFailure("Missing history menu Copy")
    }
    verifyCopy("menu", expected:edits) { menu.performActionForItem(at:index) }
    window.setContentSize(NSSize(width:700,height:480))
    settleLayout()
    let wide = measure("wide")
    precondition(wide.field.width > narrow.field.width && wide.field.height < narrow.field.height)
    precondition(wide.selection == narrow.selection)
    // An edit must reflow in place, including a blank final line and a tall change in height.
    let tail = String(repeating:"\nOne more line", count:8) + "\n"
    field.insertText(tail, replacementRange:NSRange(location:(edits as NSString).length,length:0))
    settle()
    precondition(store.rows.first?.manual == edits + tail && field.frame.height > wide.field.height)
    field.setSelectedRange(NSRange(location:(edits as NSString).length,length:(tail as NSString).length))
    field.deleteBackward(nil)
    settleLayout()
    precondition(store.rows.first?.manual == edits && field.frame.height == wide.field.height)

    // Clearing the full draft must leave a usable, empty editor on the Edits tab.
    field.selectAll(nil)
    field.deleteBackward(nil)
    settleLayout()
    precondition(store.rows.first?.manual == "" && field.string.isEmpty)
    precondition(field.window === window && field.isEditable && field.frame.height == 90)
    field.insertText(edits, replacementRange:NSRange(location:0,length:0))
    settleLayout()
    precondition(store.rows.first?.manual == edits)
    precondition(measure("restored").field == wide.field)
    window.setContentSize(NSSize(width:460,height:480))
    settleLayout()
    precondition(measure("narrow again").field == narrow.field)

    for width: CGFloat in [760, 1200, 759, 1000] {
        window.setContentSize(NSSize(width:width,height:480))
        settle()
        guard let list = probe.card?.enclosingScrollView else { preconditionFailure("Missing history list") }
        let frame = list.convert(list.bounds,to:host)
        let expected: CGFloat = width >= 760 ? 380 : width
        precondition(frame.width == expected && frame.maxX == width, "History at \(width): \(frame)")
        if width >= 760 {
            let edge = NSPoint(x:frame.minX,y:host.bounds.midY)
            precondition(host.hitTest(edge)?.accessibilityRole() != .splitter, "Draggable divider")
        }
    }
    print("PASS fixed 380 pt history pane and compact tabs")

    // The card follows the selected version. The native menu always follows the saved result.
    probe.version?.wrappedValue = 0
    settle()
    check.pasteboard.clearContents()
    probe.press?()
    settle()
    precondition(check.pasteboard.string(forType:.string) == row.text)
    menu.performActionForItem(at:index)
    settle()
    precondition(check.pasteboard.string(forType:.string) == edits)
    app.clearNotice()
    app.dot.hide()
    print("PASS history editor wrapping, editing and independent copy sources")
}
