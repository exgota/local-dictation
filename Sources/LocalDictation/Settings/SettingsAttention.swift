import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, text, repair, history
    var id: Self { self }
    var title: String {
        switch self {
        case .general: "General"
        case .text: "Text"
        case .repair: "Repair"
        case .history: "History"
        }
    }
}

enum SettingsAnchor: Hashable {
    case microphone, speechModel, accessibility, functionKey, baseURL, key, model, appleIntelligence, folder, update
    case selectionBaseURL, selectionKey, selectionModel
    var pane: SettingsPane {
        switch self {
        case .microphone, .speechModel, .accessibility, .functionKey, .update: .general
        case .baseURL, .key, .model, .appleIntelligence, .selectionBaseURL, .selectionKey, .selectionModel: .repair
        case .folder: .history
        }
    }
}

struct SettingsNotices: Equatable {
    var accessibilityOff = false
    var microphoneOff = false
    var model: ModelController.State = .ready
    var vocabularyModel: ModelController.State = .notInstalled
    var functionKeyConflict = false
}

struct SettingsAttention: Identifiable, Equatable {
    let id: SettingsAnchor
    let title: String
    let detail: String
    /// An available update is news, not a problem, so it does not mark its tab.
    var marksTab: Bool { id != .update }

    static func items(configuration: DictationConfiguration, notices: SettingsNotices, availability: AppleIntelligenceAvailability,
                      status: CloudModelCatalogStore.Status, problem: CloudModelCatalogStore.Problem?,
                      hasKey: Bool, modelID: String?, folderFailed: Bool, update: String?) -> [Self] {
        var items = [Self]()
        func add(_ anchor: SettingsAnchor, _ title: String, _ detail: String) { items.append(.init(id: anchor, title: title, detail: detail)) }
        if notices.microphoneOff { add(.microphone, "Microphone", "Access is off") }
        switch notices.model {
        case .notInstalled: add(.speechModel, "Speech model", "Not downloaded")
        case .failed(let stage, _): add(.speechModel, "Speech model", stage == .download ? "Download failed" : "Couldn’t load")
        default: break
        }
        if notices.accessibilityOff { add(.accessibility, "Accessibility", "Access is off") }
        if notices.functionKeyConflict && configuration.trigger == .function { add(.functionKey, "Dictation key", "macOS also uses fn") }
        let repair = configuration.textRepair
        if repair.mode == .cloud {
            func cloud(_ anchor: SettingsAnchor, _ reason: String) { add(anchor, "Cloud repair", repair.provider.shortName + " · " + reason) }
            if repair.endpoint == nil { cloud(.baseURL, repair.baseURL.isEmpty ? "needs base URL" : "check base URL") }
            else if status == .unreadableKey { cloud(.key, "can’t read key") }
            else if !hasKey && repair.provider != .custom { cloud(.key, "needs key") }
            else if problem == .rejectedKey { cloud(.key, "key rejected") }
            else if modelID == nil && status != .loading { cloud(.model, "choose model") }
            else if problem == .missingModel { cloud(.model, "model not found") }
        }
        if repair.mode == .appleIntelligence && availability == .disabledInSystemSettings {
            add(.appleIntelligence, "Apple Intelligence", "Turned off in macOS")
        }
        if configuration.transcriptFolder.isEnabled && folderFailed { add(.folder, "Transcript folder", "Can’t save files") }
        if let update { add(.update, "Update available", "Version " + update) }
        return items
    }
}

private struct HighlightedAnchor: EnvironmentKey { static let defaultValue: SettingsAnchor? = nil }
extension EnvironmentValues {
    var highlightedSettingsAnchor: SettingsAnchor? {
        get { self[HighlightedAnchor.self] }
        set { self[HighlightedAnchor.self] = newValue }
    }
}

private struct SettingsRowAnchor: ViewModifier {
    @Environment(\.highlightedSettingsAnchor) var highlighted
    let anchor: SettingsAnchor
    func body(content: Content) -> some View {
        content
            .background(highlighted == anchor ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .background {
                if highlighted == anchor { SettingsScrollTarget().accessibilityHidden(true) }
            }
            .animation(.easeOut(duration: 1.2), value: highlighted).id(anchor)
    }
}
/// The macOS grouped Form hosts its own NSScrollView. Its row IDs do not always
/// participate in ScrollViewReader, particularly immediately after a pane switch.
private struct SettingsScrollTarget: NSViewRepresentable {
    final class Target: NSView {
        private var revealed = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
        }
        override func layout() {
            super.layout()
            guard !revealed, window != nil, bounds.height > 0, let document = enclosingScrollView?.documentView else { return }
            revealed = true
            DispatchQueue.main.async { [weak self, weak document] in
                guard let self, let document, window != nil else { return }
                let row = convert(bounds, to: document).insetBy(dx: 0, dy: -10)
                document.scrollToVisible(row)
            }
        }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) {}
}

extension View {
    func settingsAnchor(_ anchor: SettingsAnchor) -> some View { modifier(SettingsRowAnchor(anchor: anchor)) }
}
