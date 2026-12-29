import AppKit
import Carbon

enum InsertionMode: String, CaseIterable {
    case automatic, paste, direct

    var title: String {
        switch self {
        case .automatic: return tr("Автоматически","Automatic")
        case .paste: return tr("Через ⌘V","Using ⌘V")
        case .direct: return tr("Напрямую без буфера","Direct without clipboard")
        }
    }

    func resolved(for bundle:String) -> Self {
        guard self == .automatic else {return self}
        return EditorPolicy.webApps.contains(bundle) ? .paste : .direct
    }
}

enum InsertionIssue: String, Codable {
    case permission, focus, changed, unsupported, clipboard, restore, verification, transcript
    var description:String {
        switch self {
        case .permission: return tr("Нет доступа к вставке","Insertion access missing")
        case .focus: return tr("Фокус перешёл в другое окно","Window lost focus")
        case .changed: return tr("Поле или выделение изменилось","Field or selection changed")
        case .unsupported: return tr("Поле недоступно для вставки","Unsupported field")
        case .clipboard: return tr("Буфер обмена недоступен","Clipboard unavailable")
        case .restore: return tr("Проверь буфер обмена","Check clipboard restoration")
        case .verification: return tr("Редактор не подтвердил вставку","Editor did not confirm insertion")
        case .transcript: return tr("Проверь распознанный текст","Check transcription")
        }
    }
}

// One short-lived transaction. Materialize *all* representations before clearing.
// No pasteboard data is logged, saved to disk, or used for recognition.
final class TemporaryPaste {
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let tokenType = NSPasteboard.PasteboardType("io.github.ilyasyoy.voicedictation.paste")
    private let board:NSPasteboard
    private let original:[NSPasteboardItem]
    private let token = UUID().uuidString
    private var version:Int?
    private static var pending:TemporaryPaste?

    private static func snapshot(_ board:NSPasteboard) -> [NSPasteboardItem]? {
        guard let items = board.pasteboardItems else {
            return board.types?.isEmpty == true ? [] : nil
        }
        if items.isEmpty && board.types?.isEmpty == false {return nil}
        var result:[NSPasteboardItem] = []
        var remaining = 32 * 1024 * 1024
        for item in items {
            let copy = NSPasteboardItem()
            guard !item.types.isEmpty, item.types.allSatisfy({ type in
                let name = type.rawValue.lowercased()
                return !name.contains("concealed") && !name.contains("promise") &&
                    type != transient && type != tokenType
            }) else {return nil}
            for type in item.types {
                guard let data = item.data(forType:type), data.count <= remaining,
                      copy.setData(data,forType:type) else {return nil}
                remaining -= data.count
            }
            result.append(copy)
        }
        return result
    }

    init?(_ text:String,board:NSPasteboard) {
        let start = board.changeCount
        guard Self.pending == nil, let saved = Self.snapshot(board) else {return nil}
        original = saved
        self.board = board
        let item = NSPasteboardItem()
        guard item.setString(text,forType:.string), item.setData(Data(),forType:Self.transient),
              item.setString(token,forType:Self.tokenType),board.changeCount == start else {return nil}
        let cleared = board.prepareForNewContents(with:.currentHostOnly)
        guard board.writeObjects([item]) else {
            if board.changeCount == cleared && !saved.isEmpty { _ = board.writeObjects(saved) }
            return nil
        }
        version = board.changeCount
        guard ownsClipboard else {return nil}
        Self.pending = self
    }

    var ownsClipboard:Bool {
        guard let version, board.changeCount == version else {return false}
        return board.string(forType:Self.tokenType) == token && board.changeCount == version
    }

    @discardableResult func restore() -> Bool {
        defer {version = nil; if Self.pending === self {Self.pending = nil}}
        guard ownsClipboard else {return true} // A newer copy belongs to the user.
        board.prepareForNewContents(with:.currentHostOnly)
        return original.isEmpty || board.writeObjects(original)
    }

    static func finishPending() {pending?.restore()}

    static func commandV(pid:pid_t) -> (() -> Void)? {
        guard CGPreflightPostEventAccess(),
              let down = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:false) else {return nil}
        down.flags = [.maskCommand]
        up.flags = [.maskCommand]
        return {down.postToPid(pid); up.postToPid(pid)}
    }
}
