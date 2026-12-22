import AppKit
import Carbon

enum ShortcutMode: CaseIterable {
    case hold, press
    var storageKey: String { self == .hold ? "shortcut" : "pressShortcut" }
    var title: String { self == .hold ? tr("Удержание","Hold") : tr("Нажатие","Toggle") }
    var instructions: String {
        self == .hold
            ? tr("Удерживай сочетание, пока говоришь. Отпусти, чтобы распознать речь и вставить текст.","Hold the shortcut while speaking. Release to transcribe and insert the text.")
            : tr("Нажми один раз, чтобы начать запись. Нажми ещё раз, чтобы распознать речь и вставить текст.","Press once to record. Press again to transcribe and insert the text.")
    }
}

extension Hotkey {
    private var keyName: String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Escape: return "Esc"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "⌦"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        default:
            if let name, let scalar = name.unicodeScalars.first {
                if (0xF704...0xF726).contains(scalar.value) { return "F\(scalar.value - 0xF704 + 1)" }
                if !CharacterSet.controlCharacters.contains(scalar) && scalar.properties.generalCategory != .privateUse {
                    return name
                }
            }
            return tr("Клавиша \(code)","Key \(code)")
        }
    }

    var title: String {
        let modifiers = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
            .filter { mods & UInt32($0.0) != 0 }.map { $0.1 }.joined()
        return modifiers + keyName
    }

    static func failureMessage(_ status: OSStatus) -> String {
        switch Int(status) {
        case eventHotKeyExistsErr: return tr("Сочетание уже занято.","Shortcut already taken.")
        case eventHotKeyInvalidErr: return tr("macOS не принимает это сочетание.","macOS rejected this shortcut.")
        case eventNotHandledErr: return tr("Обработчик клавиш недоступен.","Keyboard handler unavailable.")
        default: return tr("Ошибка регистрации в macOS (\(status)).","macOS registration failed (\(status)).")
        }
    }
}

// Keep shortcut capture in the main Settings window, before regular key equivalents
// (including the standard Edit menu) can act on the recorded combination.
final class ShortcutCaptureWindow: NSWindow {
    var captureKey: ((NSEvent) -> Bool)?
    var cancelCapture: (() -> Void)?
    weak var captureRow: NSView?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if captureKey?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            let inside = captureRow.map { row in
                row.window === self && row.bounds.contains(row.convert(event.locationInWindow, from:nil))
            } ?? false
            if !inside { cancelCapture?() }
        }
        if captureKey?(event) == true { return }
        super.sendEvent(event)
    }
}

struct ShortcutCapture {
    let mode: ShortcutMode
    var pending: Hotkey?
    var error: String?

    var warning: String? {
        guard let pending, pending.needsConfirmation else { return nil }
        return pending.isPlainEscape
            ? tr("Esc будет управлять записью во всех приложениях. Отменить диктовку можно будет только в меню.",
                 "Esc controls recording globally. Use the menu to cancel.")
            : tr("Клавиша будет запускать диктовку во всех приложениях. Это может мешать набору текста.",
                 "This key starts dictation in every app and may interfere with typing.")
    }
}
