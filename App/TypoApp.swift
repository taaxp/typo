import SwiftUI
import SwiftData
import Combine

@main
struct TypoApp: App {
    @State private var model = AppModel()
    private let container: ModelContainer

    init() {
        do {
            container = try SharedContainer.app()
        } catch {
            // Usually a schema/entitlement mismatch during development.
            fatalError("Could not open the Typo library: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { url in model.open(AppRoute(url: url)) }
        }
        .modelContainer(container)
    }
}

/// App-wide UI state and services.
@MainActor
@Observable
final class AppModel {
    var route: AppRoute?
    var filter: LibraryFilter? = .recents
    var scanning = false
    var presentingCode: CodeDraft?
    /// A template waiting for its fields to be filled in before copying.
    var fillingTemplate: TypoItem?
    /// An item opened from Spotlight or Siri.
    var focusedItem: TypoItem?
    var toast: String?
    /// Set by "Add Member Card…" so the Codes screen opens straight into a new member card.
    var startNewMemberCard = false
    /// Set by "Add Bank Card…" so the Vault opens straight into adding a card.
    var startNewBankCard = false

    let sync = SyncMonitor()
    let assistant = SaveAssistant()
    let vaultLock = VaultLock()
    let vault = VaultStore()
    let spotlight = SpotlightSync()

    /// Routes from URLs, intents, widgets and menus.
    func open(_ route: AppRoute?) {
        guard let route else { return }
        switch route {
        case .codes: filter = .codes
        case .vault: filter = .vault
        case .scan: scanning = true
        default: self.route = route
        }
    }

    /// Templates with fields open the fill-in sheet instead of copying straight away.
    /// Returns true when it took over the copy.
    func interceptTemplateCopy(_ items: [TypoItem]) -> Bool {
        guard items.count == 1, let item = items.first, item.isTemplate else { return false }
        let fields = Template.fields(in: item.text)
        guard !fields.isEmpty else { return false }
        fillingTemplate = item
        return true
    }

    func show(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            if toast == message { toast = nil }
        }
    }
}

/// Hooks the app lifecycle: imports the extension inbox, ages out Recents,
/// fetches link titles, starts the assistant and picks up routes set by intents.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        LibraryView()
            .overlay(alignment: .bottom) { ToastView(message: model.toast) }
            .overlay(alignment: .top) { foundCodeBanner }
            .sheet(item: Binding(get: { model.route?.isSheet == true ? model.route : nil },
                                 set: { model.route = $0 })) { route in
                NavigationStack {
                    switch route {
                    case .quickSave: QuickSaveView()
                    case .dictate: DictateView()
                    case .sync: SyncStatusView()
                    case .newCode: QRStudioView()
                    case .newCollection:
                        CollectionEditor(collection: nil) { model.filter = .collection($0) }
                    default: EmptyView()
                    }
                }
            }
            .sheet(item: $model.focusedItem) { item in
                NavigationStack { ItemDetailView(item: item) }
            }
            .sheet(item: $model.fillingTemplate) { item in
                NavigationStack { FillTemplateView(item: item) }
            }
            .fullScreenCover(isPresented: $model.scanning) { ScanView() }
            .fullScreenCover(item: $model.presentingCode) { PresentCodeView(draft: $0) }
            .task {
                #if DEBUG
                DemoData.seedIfRequested(context)
                if DemoData.wantsCollection,
                   let first = try? context.fetch(FetchDescriptor<TypoCollection>(sortBy: [SortDescriptor(\.name)])).first {
                    model.filter = .collection(first)
                }
                if let route = DemoData.requestedRoute {
                    try? await Task.sleep(for: .seconds(1))
                    model.open(route)
                }
                #endif
                model.assistant.start(container: context.container)
                model.spotlight.start(container: context.container)
                await refresh()
            }
            .onChange(of: scenePhase) { _, phase in
                // The vault's relock timer runs here, not in VaultView, so it applies
                // whichever screen was showing when the app left the foreground.
                switch phase {
                case .background:
                    model.vaultLock.didEnterBackground()
                case .active:
                    model.vaultLock.didBecomeActive()
                    if !model.vaultLock.isUnlocked { model.vault.forget() }
                    Task { await refresh() }
                default:
                    break
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .typoInboxChanged)) { _ in
                Task { await refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .typoPendingOpen).receive(on: RunLoop.main)) { _ in
                handlePendingOpen()
            }
            .onAppear { InboxObserver.start() }
    }

    /// "Found a QR code in that photo" offer.
    @ViewBuilder
    private var foundCodeBanner: some View {
        if let found = model.assistant.foundCode {
            HStack(spacing: 12) {
                HueTile(hue: Hues.named("Lagoon"), symbol: "qrcode", size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Found a QR code").font(.subheadline.weight(.semibold))
                    Text(found.payload).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button("Save") {
                    let library = TypoLibrary(context: context)
                    if case .link(let url) = found.parsed { library.save(Ingest.draft(fromURL: url)) }
                    else if let draft = Ingest.draft(fromText: found.payload) { library.save(draft) }
                    model.assistant.foundCode = nil
                    model.show("Saved")
                }
                .buttonStyle(.glass)
                Button { model.assistant.foundCode = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
            }
            .padding(12)
            .glassEffect(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func refresh() async {
        let library = TypoLibrary(context: context)
        let imported = library.importInbox()
        if imported > 0 { model.show("Saved \(imported) from Share") }
        library.ageOutRecents()
        handlePendingOpen()
        await library.fetchMissingLinkTitles()
    }
}

extension RootView {
    /// Opens a screen, code, item or collection requested by Spotlight, Siri, Shortcuts or
    /// a control. Called when the app becomes active and when an intent posts
    /// `.typoPendingOpen` while it already is; each request is removed as it is read,
    /// so it is handled once.
    func handlePendingOpen() {
        if let raw = AppGroup.defaults.string(forKey: AppGroup.Key.pendingRoute) {
            AppGroup.defaults.removeObject(forKey: AppGroup.Key.pendingRoute)
            model.open(AppRoute(rawValue: raw))
        }
        if let raw = AppGroup.defaults.string(forKey: AppGroup.Key.pendingCodeID) {
            AppGroup.defaults.removeObject(forKey: AppGroup.Key.pendingCodeID)
            if let id = UUID(uuidString: raw) {
                let codes = (try? context.fetch(FetchDescriptor<CodeItem>(predicate: #Predicate { $0.uuid == id }))) ?? []
                if let code = codes.first { model.presentingCode = CodeLibrary(context: context).draft(for: code) }
            }
        }
        guard let raw = AppGroup.defaults.string(forKey: PendingOpen.key) else { return }
        AppGroup.defaults.removeObject(forKey: PendingOpen.key)
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return }
        switch parts[0] {
        case "item":
            let items = (try? context.fetch(FetchDescriptor<TypoItem>(predicate: #Predicate { $0.uuid == id }))) ?? []
            model.focusedItem = items.first
        case "collection":
            let collections = (try? context.fetch(FetchDescriptor<TypoCollection>(predicate: #Predicate { $0.uuid == id }))) ?? []
            if let c = collections.first { model.filter = .collection(c) }
        default:
            break
        }
    }
}

extension AppRoute: Identifiable { var id: String { rawValue } }

extension Notification.Name {
    static let typoInboxChanged = Notification.Name("TypoInboxChanged")
}

/// Bridges the extension's Darwin notification into NotificationCenter.
enum InboxObserver {
    nonisolated(unsafe) private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async { NotificationCenter.default.post(name: .typoInboxChanged, object: nil) }
            },
            AppGroup.inboxDarwinNotification as CFString, nil, .deliverImmediately)
    }
}
