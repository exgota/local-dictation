import AppKit
import SwiftUI

/// A sentence naming each problem, for the tabs' help tags and spoken announcements.
extension SettingsAttention {
    static let keyboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
    static let appleIntelligenceSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!
    private var cloudReason: String { detail.components(separatedBy: " · ").last ?? detail }

    var headline: String {
        switch id {
        case .microphone: "Microphone access is off"
        case .accessibility: "Accessibility access is off"
        case .speechModel:
            switch detail {
            case "Download failed": "The speech model didn’t download"
            case "Couldn’t load": "The speech model couldn’t load"
            default: "The speech model isn’t downloaded"
            }
        case .functionKey: "macOS also uses the fn key"
        case .baseURL: cloudReason == "needs base URL" ? "Cloud repair needs a base URL" : "Check the cloud repair base URL"
        case .key:
            switch cloudReason {
            case "can’t read key": "The saved API key can’t be read"
            case "key rejected": "The provider rejected the API key"
            default: "Cloud repair needs an API key"
            }
        case .model: cloudReason == "model not found" ? "The cloud repair model wasn’t found" : "Choose a cloud repair model"
        case .selectionBaseURL: "Check the Edit selection base URL"
        case .selectionKey: "Check the Edit selection API key"
        case .selectionModel: "Choose an Edit selection model"
        case .appleIntelligence: "Apple Intelligence is off"
        case .folder: "Transcripts can’t be saved"
        case .update: "Version \(detail.replacingOccurrences(of: "Version ", with: "")) is available"
        }
    }
}

/// An available update, as a row of General. It is news, not a problem, so it carries no caution mark.
struct SettingsUpdateRow: View {
    let version: String
    let install: () -> Void

    var body: some View {
        LabeledContent("Update:") {
            HStack(spacing: 8) {
                Text("Version \(version) is available")
                Button("Install Update…", action: install)
            }
        }
    }
}

/// Speaks problems that appear while Settings is open, so VoiceOver users learn of them without finding the footnote.
@MainActor final class SettingsAttentionAnnouncer {
    private var announced: Set<SettingsAnchor>?

    func update(_ items: [SettingsAttention], window: NSWindow?) {
        let current = Set(items.filter(\.marksTab).map(\.id))
        defer { announced = current }
        guard let previous = announced, window?.isVisible == true else { return }
        let added = items.filter { $0.marksTab && current.subtracting(previous).contains($0.id) }
        guard !added.isEmpty else { return }
        let sentence = added.map(\.headline).joined(separator: ". ") + "."
        NSAccessibility.post(element: window as Any, notification: .announcementRequested,
                             userInfo: [.announcement: sentence, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
