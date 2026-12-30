import SwiftUI
import ApplicationServices

enum InsertionGuide {
    case accessibility, perApp

    static let current = forVersion(ProcessInfo.processInfo.operatingSystemVersion)

    static func forVersion(_ version: OperatingSystemVersion) -> Self {
        (version.majorVersion, version.minorVersion) >= (27, 3) ? .perApp : .accessibility
    }

    var buttonTitle: String { tr("Настроить автовставку…", "Set up automatic insertion…") }
    var privacy: String { tr("Конфиденциальность и безопасность", "Privacy & Security") }
    var pane: String {
        switch self {
        case .perApp: return tr("Обход защиты системы и приложений", "System & App Protection Override")
        case .accessibility: return tr("Универсальный доступ", "Accessibility")
        }
    }
    var path: String { tr("Системные настройки", "System Settings") + " → " + privacy + " → " + pane }

    var steps: [String] {
        switch self {
        case .perApp:
            return [
                tr("В разделе «\(privacy)» открой «\(pane)» (System & App Protection Override).",
                   "In \(privacy), open \(pane)."),
                tr("Нажми «+» и выбери Voice Dictation. Если приложение уже в списке, нажми ⓘ рядом с ним.",
                   "Click + and select Voice Dictation. If it’s already listed, click ⓘ next to it."),
                tr("Если доступна кнопка «Выбрать приложения» (Choose Apps), укажи только те, куда диктуешь, например Rex или Chrome.",
                   "If offered, click Choose Apps and select only the apps you dictate into, such as Rex or Chrome.")
            ]
        case .accessibility:
            return [
                tr("В разделе «\(privacy)» открой «\(pane)».",
                   "In \(privacy), open \(pane)."),
                tr("Включи Voice Dictation. Если приложения нет в списке, нажми «+» и выбери его в Finder.",
                   "Turn on Voice Dictation. If it isn’t listed, click + and select it in Finder.")
            ]
        }
    }

    // Use the parent pane. There is no documented URL for the new subpane.
    static let privacyURL = URL(string:"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
}

struct InsertionHelp: View {
    @ObservedObject var app: DictationApp
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colors
    @ViewState private var openFailed = false
    private var guide: InsertionGuide { app.insertionGuide }

    var body: some View {
        VStack(alignment:.leading, spacing:14) {
            Label(tr("Автовставка в редакторы","Automatic insertion"),systemImage:"text.cursor")
                .font(.title2.weight(.semibold))
            Text(tr("Voice Dictation проверяет положение курсора и вставляет текст в исходное поле.",
                    "Voice Dictation checks the cursor position and inserts text in the original field."))
            if guide == .perApp {
                Text(tr("В macOS 27.3 и новее «Универсальный доступ» предназначен для специальных средств, например экранных дикторов. Для Voice Dictation есть другой раздел.",
                        "In macOS 27.3 and later, Accessibility is for assistive tools such as screen readers. Voice Dictation uses a different pane."))
                    .fontWeight(.medium)
            }
            VStack(alignment:.leading,spacing:12) {
                ForEach(Array(guide.steps.enumerated()), id:\.offset) { index, step in
                    HStack(alignment:.firstTextBaseline,spacing:10) {
                        Image(systemName:"\(index + 1).circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                        Text(step)
                    }
                }
            }
            .padding(14).frame(maxWidth:.infinity,alignment:.leading)
            .background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            Text(guide == .perApp
                 ? tr("Даже в выбранном приложении вставка не сработает без доступа к полю. Для ⌘V нужно ещё разрешение отправлять нажатия клавиш. Текст можно скопировать из истории.",
                      "Even in a selected app, insertion requires access to the field. Pasting with ⌘V also requires permission to send keystrokes. You can copy the text from History.")
                 : tr("Без доступа можно диктовать и копировать текст из истории.",
                      "You can still dictate and copy text from History without this access."))
                .foregroundStyle(.secondary)
            if openFailed {
                Text(tr("Не удалось открыть настройки. Перейди вручную по пути ниже.",
                        "Couldn’t open System Settings. Follow this path manually."))
                Text(guide.path)
            }
            HStack {
                if guide == .accessibility {
                    Button(tr("Показать в Finder","Show in Finder")) {
                        guard app.check == nil else { return }
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                }
                Spacer()
                Button(tr("Закрыть","Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Открыть настройки macOS","Open System Settings"),action:openSettings)
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("insertion-open-settings")
            }
        }
        .fixedSize(horizontal:false,vertical:true)
        .padding(24).frame(width:480)
        .background(Color(nsColor:.windowBackgroundColor))
        .tint(colors == .dark ? Color(red:0.80,green:0.72,blue:0.95) : Color(red:120/255,green:86/255,blue:177/255))
    }

    private func openSettings() {
        if let check = app.check {
            check.openedGuide = guide
            return
        }
        if guide == .accessibility && !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)
        }
        openFailed = !NSWorkspace.shared.open(InsertionGuide.privacyURL)
    }
}
