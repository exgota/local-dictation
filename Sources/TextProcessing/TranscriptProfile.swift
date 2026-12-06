import Foundation

/// Individually toggleable processing steps. Every step is opt-in.
public struct ProcessingOptions: Codable, Equatable, Sendable {
    public var vocabularyCorrections: Bool
    public var spokenPunctuation: Bool
    public var scratchThat: Bool
    public var fillerRemoval: Bool
    public var capitalizeFirst: Bool
    public var terminalPunctuation: Bool

    public init(
        vocabularyCorrections: Bool = false,
        spokenPunctuation: Bool = false,
        scratchThat: Bool = false,
        fillerRemoval: Bool = false,
        capitalizeFirst: Bool = false,
        terminalPunctuation: Bool = false
    ) {
        self.vocabularyCorrections = vocabularyCorrections
        self.spokenPunctuation = spokenPunctuation
        self.scratchThat = scratchThat
        self.fillerRemoval = fillerRemoval
        self.capitalizeFirst = capitalizeFirst
        self.terminalPunctuation = terminalPunctuation
    }
}

/// How dictated text is treated in a given kind of application.
public enum TranscriptProfile: String, Codable, CaseIterable, Sendable {
    /// Verbatim text; only vocabulary corrections, when enabled.
    case verbatim
    /// Conversational text: scratch that, spoken punctuation, filler removal, capitalization and terminal punctuation,
    /// plus vocabulary corrections when enabled.
    case chat
    /// Verbatim text for code editors.
    case code
    /// Verbatim text for terminals. Formats like `.code`, but kept apart so features that edit or respace text already
    /// in the field can leave a shell prompt alone while still acting in code editors.
    case terminal
    /// Produces no text (password managers).
    case suppressed

    public var displayName: String {
        switch self {
        case .verbatim: return "Default"
        case .chat: return "Chat"
        case .code: return "Code"
        case .terminal: return "Terminal"
        case .suppressed: return "Suppressed"
        }
    }

    /// False only for `.suppressed`.
    public var producesText: Bool { self != .suppressed }

    /// The processing steps this profile enables by default.
    public func defaultOptions(vocabularyCorrectionsEnabled: Bool = true) -> ProcessingOptions {
        switch self {
        case .verbatim, .code, .terminal:
            return ProcessingOptions(vocabularyCorrections: vocabularyCorrectionsEnabled)
        case .chat:
            return ProcessingOptions(
                vocabularyCorrections: vocabularyCorrectionsEnabled, spokenPunctuation: true, scratchThat: true,
                fillerRemoval: true, capitalizeFirst: true, terminalPunctuation: true)
        case .suppressed:
            return ProcessingOptions()
        }
    }


}

/// Chooses a profile from the frontmost application's bundle identifier.
public struct ProfileResolver: Codable, Equatable, Sendable {
    /// Explicit per-application profiles; these win over built-in defaults.
    public var overrides: [String: TranscriptProfile]
    /// Profile for applications that are neither overridden nor built in.
    public var defaultProfile: TranscriptProfile

    public init(overrides: [String: TranscriptProfile] = [:], defaultProfile: TranscriptProfile = .verbatim) {
        self.overrides = overrides
        self.defaultProfile = defaultProfile
    }

    private enum CodingKeys: String, CodingKey { case overrides, defaultProfile }

    private struct ApplicationKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    /// Decode each override independently so an unrelated typo cannot remove a protected app.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        overrides = [:]
        if container.contains(.overrides) {
            let entries = try container.nestedContainer(keyedBy: ApplicationKey.self, forKey: .overrides)
            for key in entries.allKeys {
                overrides[key.stringValue] = try? entries.decode(TranscriptProfile.self, forKey: key)
            }
        }
        defaultProfile = container.contains(.defaultProfile)
            ? (try? container.decode(TranscriptProfile.self, forKey: .defaultProfile)) ?? .suppressed : .verbatim
    }

    public static let builtInProfiles: [String: TranscriptProfile] = {
        var profiles: [String: TranscriptProfile] = [:]
        let suppressed = [
            "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.Passwords",
            "com.dashlane.Dashlane", "com.lastpass.LastPass", "org.keepassxc.keepassxc",
        ]
        let terminal = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty"]
        let code = [
            "com.microsoft.VSCode", "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.t3tools.t3code",
        ]
        let chat = [
            "com.tinyspeck.slackmacgap", "com.hnc.Discord", "ru.keepcoder.Telegram", "net.whatsapp.WhatsApp",
            "com.apple.MobileSMS", "com.anthropic.claudefordesktop", "com.openai.chat",
        ]
        for identifier in suppressed { profiles[identifier] = .suppressed }
        for identifier in terminal { profiles[identifier] = .terminal }
        for identifier in code { profiles[identifier] = .code }
        for identifier in chat { profiles[identifier] = .chat }
        return profiles
    }()

    /// Resolves the profile for `bundleIdentifier` (compared ignoring case): overrides, built-ins, then the default.
    /// Returns the default profile when `bundleIdentifier` is nil.
    public func profile(forBundleIdentifier bundleIdentifier: String?) -> TranscriptProfile {
        guard let bundleIdentifier else { return defaultProfile }
        return Self.lookup(bundleIdentifier, in: overrides) ?? Self.lookup(bundleIdentifier, in: Self.builtInProfiles)
            ?? defaultProfile
    }

    private static func lookup(_ identifier: String, in profiles: [String: TranscriptProfile]) -> TranscriptProfile? {
        if let exact = profiles[identifier] { return exact }
        return profiles.first { $0.key.caseInsensitiveCompare(identifier) == .orderedSame }?.value
    }
}
