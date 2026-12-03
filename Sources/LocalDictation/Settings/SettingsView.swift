import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject private var catalogs: CloudModelCatalogStore
    var notices = SettingsNotices()
    var availability = FoundationModelsRepairer.availability
    var initialPane: SettingsPane? = nil
    var startsExpanded = false
    var showHistory: () -> Void = {}
    var suspendShortcuts: (Bool) -> Void = { _ in }
    var previewSound: () -> Void = {}
    var openPermission: (String) -> Void = { _ in }
    var download: () -> Void = {}
    var cancelDownload: () -> Void = {}
    var checkForUpdates: () -> Void = {}

    @SceneStorage("settings.pane") private var rememberedPane = SettingsPane.general
    @State private var selection: SettingsPane?
    @State private var highlighted: SettingsAnchor?
    @State private var revealTask: Task<Void, Never>?
    @FocusState private var focused: SettingsAnchor?

    init(settings: DictationSettings, notices: SettingsNotices = .init(),
         availability: AppleIntelligenceAvailability = FoundationModelsRepairer.availability,
         initialPane: SettingsPane? = nil, startsExpanded: Bool = false,
         showHistory: @escaping () -> Void = {}, suspendShortcuts: @escaping (Bool) -> Void = { _ in },
         previewSound: @escaping () -> Void = {}, openPermission: @escaping (String) -> Void = { _ in },
         download: @escaping () -> Void = {}, cancelDownload: @escaping () -> Void = {}, checkForUpdates: @escaping () -> Void = {}) {
        self.settings = settings
        self.catalogs = settings.modelCatalogs
        self.notices = notices
        self.availability = availability
        self.initialPane = initialPane
        self.startsExpanded = startsExpanded
        self.showHistory = showHistory
        self.suspendShortcuts = suspendShortcuts
        self.previewSound = previewSound
        self.openPermission = openPermission
        self.download = download
        self.cancelDownload = cancelDownload
        self.checkForUpdates = checkForUpdates
    }

    var body: some View {
        let repair = settings.configuration.textRepair
        let selected = selection ?? initialPane ?? rememberedPane
        let attention = SettingsAttention.items(configuration: settings.configuration, notices: notices, availability: availability,
            status: catalogs.status, problem: catalogs.problem, hasKey: catalogs.location != nil,
            modelID: repair.resolvedModel(catalog: catalogs.models(for: repair.endpoint)),
            folderFailed: settings.failedTranscriptFolder == settings.configuration.transcriptFolder.url, update: settings.pendingUpdateVersion)
        return NavigationSplitView {
            List(SettingsPane.allCases, selection: Binding<SettingsPane?>(get: { selected }, set: { pane in
                if let pane { select(pane) }
            })) { pane in
                Label {
                    Text(pane.title)
                } icon: {
                    Image(systemName: pane.symbol).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 22, height: 22)
                        .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: 6))
                }
                .badge(attention.filter { $0.id.pane == pane }.count).tag(pane)
            }
            .safeAreaInset(edge: .bottom) {
                SettingsAttentionBanner(items: attention, reveal: reveal, expanded: startsExpanded)
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 196, ideal: 196, max: 196)
        } detail: {
            Group {
                switch selected {
                case .general:
                    GeneralPane(settings: settings, notices: notices, suspendShortcuts: suspendShortcuts,
                                previewSound: previewSound, openPermission: openPermission, checkForUpdates: checkForUpdates)
                case .modelsAndRepair:
                    ModelsAndRepairPane(settings: settings, catalogs: catalogs, model: notices.model,
                        availability: availability, focused: $focused, download: download, cancelDownload: cancelDownload)
                case .textAndRules: TextAndRulesPane(settings: settings)
                case .privacyAndHistory: PrivacyAndHistoryPane(settings: settings, showHistory: showHistory)
                }
            }
            .environment(\.highlightedSettingsAnchor, highlighted)
            .formStyle(.grouped).toggleStyle(.switch)
            .scrollEdgeEffectStyle(.hard, for: .top)
            .toolbarBackground(Color(nsColor: .windowBackgroundColor), for: .windowToolbar)
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    Text(selected.title).font(.system(size: 15, weight: .semibold)).padding(.leading, 8)
                }.sharedBackgroundVisibility(.hidden)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { catalogs.load(settings) }
        .onChange(of: repair.mode) { catalogs.load(settings) }
        .onChange(of: repair.endpoint) { catalogs.load(settings) }
        .onDisappear { revealTask?.cancel() }
    }

    private func select(_ pane: SettingsPane) {
        selection = pane
        if initialPane == nil { rememberedPane = pane }
    }

    private func reveal(_ anchor: SettingsAnchor) {
        revealTask?.cancel()
        select(anchor.pane)
        highlighted = nil
        revealTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            highlighted = anchor
            focused = anchor
            try? await Task.sleep(for: .milliseconds(1200))
            if !Task.isCancelled { highlighted = nil }
        }
    }

}
