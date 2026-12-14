import AppIntents
import Foundation

/// Opens Typo straight to Quick Save (paste + tag). Used by the Control Centre
/// control, the Lock Screen widget and the Action button.
///
/// Why open the app instead of saving silently in the background: reading the
/// clipboard from the background is not permitted, and a programmatic read in the
/// foreground shows the "Allow Paste?" prompt. Quick Save uses the system Paste
/// button, which never prompts. For a fully silent save, use the "Save to Typo"
/// action in a Shortcut after Shortcuts' own "Get Clipboard" step.
struct OpenQuickSaveIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick Save to Typo"
    static let description = IntentDescription("Opens Typo ready to save what's on your clipboard and tag it.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        AppGroup.defaults.set(AppRoute.quickSave.rawValue, forKey: AppGroup.Key.pendingRoute)
        // Same as `.typoPendingOpen` (TypoEntities.swift), spelt out because the widgets
        // extension compiles this file without that one. Lets the app pick the route
        // up straight away when it is already in the foreground.
        NotificationCenter.default.post(name: Notification.Name("TypoPendingOpen"), object: nil)
        return .result()
    }
}

/// Deep-link destinations, used by intents (via shared defaults) and the `typo://` URL scheme.
enum AppRoute: String {
    // Sheets
    case quickSave = "quicksave"
    case dictate = "dictate"
    case sync = "sync"
    case newCode = "newcode"
    case newCollection = "newcollection"
    // Full-screen camera (iPhone/iPad)
    case scan = "scan"
    // Sidebar destinations
    case codes = "codes"
    case vault = "vault"

    var isSheet: Bool { [.quickSave, .dictate, .sync, .newCode, .newCollection].contains(self) }

    init?(url: URL) {
        guard url.scheme == "typo", let host = url.host() else { return nil }
        self.init(rawValue: host)
    }

    var url: URL { URL(string: "typo://\(rawValue)")! }
}
