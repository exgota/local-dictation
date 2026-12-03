import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, modelsAndRepair, textAndRules, privacyAndHistory
    var id: Self { self }
    var title: String {
        switch self {
        case .general: "General"
        case .modelsAndRepair: "Models & repair"
        case .textAndRules: "Text & rules"
        case .privacyAndHistory: "Privacy & history"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .modelsAndRepair: "sparkles"
        case .textAndRules: "textformat"
        case .privacyAndHistory: "hand.raised.fill"
        }
    }
    var tint: Color {
        switch self {
        case .general: .gray
        case .modelsAndRepair: .purple
        case .textAndRules: .orange
        case .privacyAndHistory: .blue
        }
    }
}

enum SettingsAnchor: Hashable {
    case microphone, speechModel, accessibility, functionKey, baseURL, key, model, appleIntelligence, folder, update
    var pane: SettingsPane {
        switch self {
        case .microphone, .accessibility, .functionKey, .update: .general
        case .folder: .privacyAndHistory
        default: .modelsAndRepair
        }
    }
}

struct SettingsNotices {
    var accessibilityOff = false
    var microphoneOff = false
    var model: ModelController.State = .ready
    var functionKeyConflict = false
}

struct SettingsAttention: Identifiable, Equatable {
    let id: SettingsAnchor
    let title: String
    let detail: String
    var tint: Color {
        switch id {
        case .microphone, .speechModel, .accessibility: .red
        case .update: .accentColor
        default: .orange
        }
    }

    static func items(configuration: DictationConfiguration, notices: SettingsNotices, availability: AppleIntelligenceAvailability,
                      status: CloudModelCatalogStore.Status, problem: CloudModelCatalogStore.Problem?,
                      hasKey: Bool, modelID: String?, folderFailed: Bool, update: String?) -> [Self] {
        var items = [Self]()
        func add(_ anchor: SettingsAnchor, _ title: String, _ detail: String) { items.append(.init(id: anchor, title: title, detail: detail)) }
        if notices.microphoneOff { add(.microphone, "Microphone", "Access is off") }
        switch notices.model {
        case .notInstalled: add(.speechModel, "Speech model", "Not downloaded")
        case .failed: add(.speechModel, "Speech model", "Download failed")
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

struct SettingsAttentionBanner: View {
    let items: [SettingsAttention]
    let reveal: (SettingsAnchor) -> Void
    @State var expanded = false

    var body: some View {
        if let first = items.first {
            VStack(alignment: .leading, spacing: 4) {
                if expanded && items.count > 1 {
                    ScrollView { VStack(alignment: .leading, spacing: 6) { ForEach(items) { row($0) } } }
                        .frame(height: min(180, CGFloat(items.count) * 38))
                } else { row(first) }
                if items.count > 1 {
                    Button(expanded ? "Show less" : "+\(items.count - 1) more") { expanded.toggle() }
                        .accessibilityLabel(expanded ? "Show less" : "\(items.count - 1) more")
                        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        .font(.caption.weight(.medium)).padding(.leading, 14)
                }
            }
            .buttonStyle(.plain)
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(first.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            .padding(10)
            .onChange(of: first, initial: true) { _, item in
                AccessibilityNotification.Announcement("Needs attention: \(item.title), \(item.detail)").post()
            }
        }
    }

    private func row(_ item: SettingsAttention) -> some View {
        Button { reveal(item.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(item.tint).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.callout.weight(.semibold))
                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.accessibilityLabel("\(item.title), \(item.detail)")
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
