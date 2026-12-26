import SwiftUI

final class CurrentView:NSView {
    override var isFlipped:Bool { true }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    weak var owner:DotPanel?
    var onDraw: ((CurrentFrame) -> Void)?
    override func draw(_ dirtyRect:NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        guard let owner else { return }
        let brackets = window === owner.panel && owner.hintAvailable
        owner.frame.draw(c,in:bounds,context:brackets,
                         dark:effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua)
        onDraw?(owner.frame)
    }
}

struct Brand:NSViewRepresentable {
    let owner:DotPanel
    func makeNSView(context:Context) -> CurrentView {
        let view = CurrentView()
        view.owner = owner
        owner.homeMark = view
        return view
    }
    func updateNSView(_ view:CurrentView,context:Context) { owner.homeMark = view; view.needsDisplay = true }
}
