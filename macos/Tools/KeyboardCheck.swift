import AppKit
import Carbon
import ApplicationServices

// The desktop fixture writes its PID to a new, per-run folder. Only that
// application's own windows and its isolated preferences may be inspected.
let folder = URL(fileURLWithPath:CommandLine.arguments[1])
let bundle = URL(fileURLWithPath:CommandLine.arguments[2]).resolvingSymlinksInPath()
func fail(_ reason:String) -> Never { print("FAIL",reason); exit(1) }
func waitFor(_ reason:String,steps:Int = 50,_ condition:()->Bool) {
    for _ in 0..<steps {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        if condition() { return }
    }
    fail(reason)
}
let ready = folder.appendingPathComponent("ready")
waitFor("No fixture") { FileManager.default.fileExists(atPath:ready.path) }
guard let id = UUID(uuidString:folder.lastPathComponent),
      let pid = Int32(try String(contentsOf:ready,encoding:.utf8)),pid > 0,
      let app = NSRunningApplication(processIdentifier:pid),
      app.bundleIdentifier == "io.github.ilyasyoy.voicedictation.mac",
      app.bundleURL?.resolvingSymlinksInPath().path == bundle.path,
      app.activationPolicy == .regular,AXIsProcessTrusted(), CGPreflightPostEventAccess()
else { fail("Test app or driver unavailable") }
let root = AXUIElementCreateApplication(pid)
func attr(_ item:AXUIElement,_ name:String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item,name as CFString,&value) == .success else { return nil }
    return value
}
func elements(_ item:AXUIElement, _ depth:Int = 0) -> [AXUIElement] {
    guard depth < 14 else {return []}
    return [item] + ((attr(item,kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap { elements($0,depth+1) }
}
func windows() -> [AXUIElement] { (attr(root,kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
func has(_ title:String) -> Bool { windows().contains {attr($0,kAXTitleAttribute) as? String == title} }
func button(_ title:String) -> AXUIElement? {
    for window in windows() {
        for el in elements(window) where attr(el,kAXRoleAttribute) as? String == kAXButtonRole {
            if [kAXTitleAttribute,kAXDescriptionAttribute].contains(where:{attr(el,$0) as? String == title}) { return el }
        }
    }
    return nil
}
func front() -> Bool { !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
func command(_ code:Int) {
    guard front() else { fail("Fixture lost focus") }
    for down in [true,false] {
        let event = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(code),keyDown:down)!
        event.flags = [.maskCommand]
        event.postToPid(pid)
    }
}
waitFor("Home window") { front() && has("Voice Dictation") }
func frame(_ w: AXUIElement) -> CGRect? {
    guard let pos = attr(w,kAXPositionAttribute), let size = attr(w,kAXSizeAttribute),
          CFGetTypeID(pos) == AXValueGetTypeID(),CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(pos as! AXValue,.cgPoint,&point),
          AXValueGetValue(size as! AXValue,.cgSize,&dimensions) else {return nil}
    return CGRect(origin:point,size:dimensions)
}
func press(_ button:AXUIElement?) {
    guard let button,front(), AXUIElementPerformAction(button,kAXPressAction as CFString) == .success else { fail("Press control") }
}
func panel(_ width:CGFloat) -> AXUIElement? {
    windows().first { w in
        guard let bounds = frame(w) else { return false }
        return abs(bounds.width-width)<1 && abs(bounds.height-68)<1
    }
}
if ["--quick","--quick-mouse"].contains(CommandLine.arguments.last ?? "") {
    func marker(_ name:String) -> Bool { FileManager.default.fileExists(atPath:folder.appendingPathComponent(name).path) }
    func control(_ id:String) -> AXUIElement? {
        for w in windows() {
            if id != "show-quick-panel" && frame(w)?.width != 328 { continue }
            if let el = elements(w).first(where:{attr($0,kAXIdentifierAttribute) as? String == id}) { return el }
        }
        return nil
    }
    func click(_ id:String) {
        waitFor("Enabled "+id) { control(id).flatMap { attr($0,kAXEnabledAttribute) as? Bool } == true }
        press(control(id))
        print("PASS press",id)
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
    }
    func scroll(_ delta:Int32, at point:CGPoint) {
        guard front(),let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,
                                         wheel1:delta,wheel2:0,wheel3:0) else { fail("Scroll event") }
        event.location = point
        var hit: AXUIElement?
        var target: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
              let hit, AXUIElementGetPid(hit,&target) == .success, target == pid
        else { fail("Scroll target outside fixture") }
        event.post(tap:.cghidEventTap)
        RunLoop.current.run(until:Date().addingTimeInterval(0.25))
    }
    let testMouse = CommandLine.arguments.last == "--quick-mouse"
    if testMouse { command(kVK_ANSI_Comma) }
    click("show-quick-panel")
    func statusItem() -> AXUIElement? {
        guard let extras = attr(root,"AXExtrasMenuBar"), CFGetTypeID(extras) == AXUIElementGetTypeID() else { return nil }
        return elements(extras as! AXUIElement).first { attr($0,kAXRoleAttribute) as? String == "AXMenuBarItem" }
    }
    if testMouse {
        func logoClick() {
            guard front(), let logo = statusItem(), let rect = frame(logo),
                  rect.width > 0, rect.height > 0 else { fail("Test logo unavailable") }
            let point = CGPoint(x:rect.midX,y:rect.midY)
            waitFor("Pointer does not hit test logo",steps:12) {
                var hit:AXUIElement?
                let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit)
                guard front(),result == .success,let hit else {return false}
                return CFEqual(hit,logo)
            }
            for type in [CGEventType.leftMouseDown,.leftMouseUp] {
                guard let event = CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left)
                else {fail("Mouse event")}
                event.setIntegerValueField(.mouseEventClickState,value:1)
                event.post(tap:.cghidEventTap)
                RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.32))
        }
        for i in 1...4 {
            logoClick()
            let opened = control("quick-record") != nil
            print("Mouse click",i,"open",opened)
            guard opened == (i % 2 == 1) else { fail("Repeated click reopened panel") }
            if i == 1 {
                guard control("quick-empty") != nil,control("quick-offline") == nil else {fail("Expected empty history")}
                click("quick-section-settings")
            } else if i == 3 {
                guard control("quick-offline") != nil else {fail("Settings not restored")}
                click("quick-section-statistics")
            }
        }
        func openFromHeader() {
            press(statusItem())
            waitFor("Header") { control("quick-open") != nil }
            guard control("quick-summary") != nil else {fail("Statistics not restored")}
            guard let logo = control("quick-open").flatMap(frame),
                  let record = control("quick-record").flatMap(frame),logo.maxY <= record.minY else {
                fail("Open button must be in the header")
            }
            click("quick-open")
            waitFor("Open must dismiss the panel and restore one main window") {
                let main = windows().filter { attr($0,kAXTitleAttribute) as? String == "Voice Dictation" }
                return front() && control("quick-record") == nil && main.count == 1 &&
                    attr(main[0],kAXFocusedAttribute) as? Bool == true
            }
        }
        openFromHeader()
        guard let main = windows().first(where:{ attr($0,kAXTitleAttribute) as? String == "Voice Dictation" }),
              AXUIElementSetAttributeValue(main,kAXMinimizedAttribute as CFString,kCFBooleanTrue) == .success
        else { fail("Minimize main window") }
        waitFor("Minimized") { attr(main,kAXMinimizedAttribute) as? Bool == true }
        openFromHeader()
        command(kVK_ANSI_W)
        waitFor("Closed") { !has("Voice Dictation") }
        openFromHeader()
        print("PASS header opens visible, minimized and closed main window")
        command(kVK_ANSI_Q)
        waitFor("Termination") {app.isTerminated}
        print("PASS mouse toggle and section restoration")
        exit(0)
    }
    if let item = statusItem(),
       AXUIElementPerformAction(item,kAXPressAction as CFString) == .success {
        print("PASS status AXPress")
    } else {
        try Data().write(to:folder.appendingPathComponent("open"))
        print("Using status button performClick")
    }
    let entries = folder.appendingPathComponent("entries")
    waitFor("Recent history",steps:100) { marker("entries") }
    let copies = try String(contentsOf:entries,encoding:.utf8).split(separator:"\n").map { "quick-copy-" + $0 }
    guard copies.count == 4, control(copies[0]) != nil, control(copies[1]) != nil,
          control(copies[2]) == nil, control(copies[3]) == nil else { fail("Recent copy actions") }
    click(copies[1])
    click("quick-section-statistics")
    waitFor("Summary") { marker("summary") && control("quick-summary") != nil }
    click("quick-section-settings")
    waitFor("Compact panel") { marker("compact") }
    guard let compact = windows().compactMap(frame).first(where:{ $0.width == 328 && $0.height == 300 }),
          let before = control("quick-pin").flatMap(frame) else { fail("Compact settings geometry") }
    scroll(-200,at:CGPoint(x:compact.midX,y:compact.midY))
    print("Compact panel",compact,"pin",before,"after",String(describing:control("quick-pin").flatMap(frame)))
    waitFor("Compact settings scroll") {
        guard let after = control("quick-pin").flatMap(frame) else { return false }
        return after.midY < before.midY && compact.contains(after)
    }
    try Data().write(to:folder.appendingPathComponent("scrolled"))
    print("PASS compact panel scrolls")
    waitFor("Panel",steps:80) { marker("started") }
    for id in ["edit-enabled","edit-decide","edit-fast"] { click(id) }
    guard let row = control("edit-model").flatMap(frame),
          let pin = control("quick-pin").flatMap(frame),
          let panel = windows().compactMap(frame).first(where:{ $0.width == 328 }),
          panel.contains(row),panel.contains(pin) else { fail("Quick controls outside panel") }
    for delta:Int32 in [-80,80] {
        scroll(delta,at:CGPoint(x:panel.midX,y:row.midY))
        guard control("edit-model").flatMap(frame) == row,control("quick-pin").flatMap(frame) == pin
        else { fail("Quick settings moved on scroll") }
    }
    print("PASS quick controls stay in place")
    for model in ["gpt-4.1-mini","gpt-6-luna"] {
        guard let picker = control("edit-model") else {fail("No model picker")}
        press(picker)
        waitFor("Model list") {
            elements(picker).contains { attr($0,kAXTitleAttribute) as? String == model }
        }
        press(elements(picker).first {attr($0,kAXTitleAttribute) as? String == model})
        waitFor("Model selection") { control("edit-model").flatMap{attr($0,kAXValueAttribute) as? String} == model }
        print("PASS model",model)
        RunLoop.current.run(until: Date().addingTimeInterval(0.55))
        guard let resized = windows().compactMap(frame).first(where:{ $0.width == 328 }),
              resized.minY == panel.minY,control("edit-model").flatMap(frame)?.midY == row.midY,
              model == "gpt-6-luna" ? resized == panel : resized.height < panel.height
        else { fail("Quick panel must fit its rows and stay anchored") }
    }
    for id in ["quick-offline","quick-pin","quick-record"] { click(id) }
    guard let toggle = control("quick-offline"),attr(toggle,kAXEnabledAttribute) as? Bool == false else {fail("Offline must be locked")}
    click("quick-section-statistics")
    click("quick-cancel")
    click("quick-section-history")
    click("quick-record")
    RunLoop.current.run(until:Date().addingTimeInterval(1))
    click("quick-record")
    waitFor("Result",steps:450) {marker("done")}
    print("PASS quick actions")
    exit(0)
}
if CommandLine.arguments.last == "--panel" {
    guard let screen = NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}),
          let origin = NSScreen.screens.first?.frame.maxY else {fail("No current screen")}
    let safe = screen.visibleFrame
    guard panel(68) == nil else {fail("Unexpected idle panel")}
    press(button("Начать диктовку"))
    waitFor("Start button did not record") { FileManager.default.fileExists(atPath:folder.appendingPathComponent("recording").path) }
    waitFor("Panel missing") { panel(68) != nil }
    guard let bar = panel(68),let rect = frame(bar) else {fail("Recording bar")}
    guard abs(rect.midX-safe.midX) < 2,abs(origin-rect.maxY-safe.minY-20) < 2,
          attr(bar,kAXFocusedAttribute) as? Bool != true,
          let main = windows().first(where:{attr($0,kAXTitleAttribute) as? String == "Voice Dictation"}),
          attr(main,kAXFocusedAttribute) as? Bool == true else {fail("Panel stole focus or misplaced")}
    print("PASS main button, centered 68x68 panel 20pt above visible edge, focus stayed in home")
    let stop = elements(bar).first { el in
        attr(el,kAXRoleAttribute) as? String == kAXButtonRole &&
        [kAXDescriptionAttribute,kAXTitleAttribute].contains(where:{attr(el,$0) as? String == "Остановить и распознать"})
    }
    press(stop)
    waitFor("Stop via panel",steps:400) {FileManager.default.fileExists(atPath:folder.appendingPathComponent("closed").path)}
    command(kVK_ANSI_0)
    waitFor("Menu restore") {FileManager.default.fileExists(atPath:folder.appendingPathComponent("reopened").path)}
    print("PASS panel stop, local Parakeet result, command reopen")
    exit(0)
}
let homeLabels = ["Начать диктовку","Настройки","Статистика"]
func homeControlsVisible() -> Bool {
    button("Назад") == nil && homeLabels.allSatisfy { button($0) != nil }
}
waitFor("Home controls") { homeControlsVisible() }
guard let home = windows().first(where:{attr($0,kAXTitleAttribute) as? String == "Voice Dictation"}) else {fail("Home")}
func inlinePage(_ name:String,showsDictation:Bool = true) -> Bool {
    let visible = windows()
    let dictationVisible = button("Начать диктовку") != nil
    guard visible.count == 1,CFEqual(visible[0],home),
          button("Назад") != nil,dictationVisible == showsDictation,
          button("Настройки") == nil,button("Статистика") == nil else { return false }
    return elements(home).contains { el in
        let role = attr(el,kAXRoleAttribute) as? String
        return (role == "AXHeading" || role == kAXStaticTextRole) &&
            [kAXDescriptionAttribute,kAXValueAttribute].contains { attr(el,$0) as? String == name }
    }
}
press(button("Статистика"))
waitFor("Statistics with Back only") { inlinePage("Статистика") }
press(button("Назад"))
waitFor("Back from statistics") { homeControlsVisible() }
press(button("Настройки"))
waitFor("Settings with Back only") { inlinePage("Настройки") }
let switchToToggle = "Переключить на нажатие"
let switchToHold = "Переключить на удержание"
waitFor("Switch to toggle available") { button(switchToToggle) != nil }
press(button(switchToToggle))
waitFor("Toggle selected") { button(switchToHold) != nil }
press(button(switchToHold))
waitFor("Hold selected") { button(switchToToggle) != nil }
print("PASS switch the same shortcut to toggle and back from Settings")
press(button("Назад"))
waitFor("Back from settings") { homeControlsVisible() }
command(kVK_ANSI_Comma)
waitFor("Settings via Command-Comma") { inlinePage("Настройки") }
command(kVK_ANSI_LeftBracket)
waitFor("Command-[ back") { homeControlsVisible() }
print("PASS one main window, statistics, settings, Back, Command-Comma, Command-[")
// In the compact layout, the detail replaces the selected Dictation tab.
var compactSize = CGSize(width:375,height:520)
guard let size = AXValueCreate(.cgSize,&compactSize),
      AXUIElementSetAttributeValue(home,kAXSizeAttribute as CFString,size) == .success else { fail("Resize home") }
waitFor("Compact Dictation tab") { (frame(home)?.width ?? .infinity) < 760 && homeControlsVisible() }
for name in ["Статистика","Настройки"] {
    press(button(name))
    waitFor("Compact "+name) { inlinePage(name,showsDictation:false) }
    press(button("Назад"))
    waitFor("Return to Dictation") { homeControlsVisible() }
}
print("PASS compact statistics and settings return to Dictation")
command(kVK_ANSI_W)
waitFor("Close main window") { !has("Voice Dictation") && !app.isTerminated }
print("PASS Command-W")
command(kVK_ANSI_0)
waitFor("Restore main window") { has("Voice Dictation") }
print("PASS Command-0")
command(kVK_ANSI_Q)
waitFor("Quit") { app.isTerminated }
UserDefaults.standard.removePersistentDomain(forName:"io.github.ilyasyoy.voicedictation.check."+id.uuidString)
print("PASS Command-Q")
