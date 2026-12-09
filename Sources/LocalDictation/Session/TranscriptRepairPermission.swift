import AppKit
import Carbon.HIToolbox
import TextProcessing

/// Consent and target protection apply both when speech is captured and when a repair is attempted.
struct TranscriptRepairPermission: Equatable {
    var local = false
    var cleanupTagger = false
    struct Destination: Equatable, Sendable {
        let endpoint: RepairEndpoint
        let modelPreference: String
    }
    var cloud: Destination?

    func intersection(with other: Self) -> Self {
        .init(local: local && other.local, cleanupTagger: cleanupTagger && other.cleanupTagger,
              cloud: cloud == other.cloud ? cloud : nil)
    }

    @MainActor static func context(for target: InsertionTarget, configuration: DictationConfiguration) -> TranscriptRepairContext {
        .init(bundleIdentifier: target.bundleIdentifier, profile: configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier),
              wasSecure: target.wasSecure, secureInput: IsSecureEventInputEnabled(),
              excludedApplications: configuration.textRepair.excludedApplications)
    }

    @MainActor static func consent(for target: InsertionTarget?, configuration: DictationConfiguration,
                                   purpose: TextModelPurpose = .repair,
                                   availability: AppleIntelligenceAvailability = FoundationModelsRepairer.availability) -> Self {
        guard let target, !configuration.modelProcessingRestricted else { return .init() }
        let settings: TextRepairConfiguration
        switch purpose {
        case .repair:
            guard context(for: target, configuration: configuration).permitsRepair else { return .init() }
            settings = configuration.textRepair
        case .selectionEdit:
            guard SelectionCapture.gate(target, configuration: configuration) == nil else { return .init() }
            switch configuration.selectionEdit.mode {
            case .followRepair:
                // Existing Edit shortcuts always use Apple Intelligence when no cloud edit is available.
                return .init(local: availability == .available, cloud: destination(for: configuration.textRepair))
            case .appleIntelligence: return .init(local: availability == .available)
            case .cloud: settings = configuration.selectionEdit.cloudConfiguration
            }
        }
        let profile = configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier)
        let cleanupTagger = purpose == .repair && (profile == .verbatim || profile == .chat)
        switch settings.mode {
        case .off: return .init()
        case .appleIntelligence: return .init(local: availability != .unsupported, cleanupTagger: cleanupTagger)
        case .cloud:
            let mayUseLocal = purpose == .selectionEdit ? availability == .available : availability != .unsupported
            return .init(local: settings.offlineFallback && mayUseLocal, cloud: destination(for: settings))
        }
    }

    private static func destination(for settings: TextRepairConfiguration) -> Destination? {
        guard settings.mode == .cloud else { return nil }
        return settings.endpoint.map { Destination(endpoint: $0, modelPreference: settings.modelID) }
    }

    /// An external app may not have built its AX tree at press time. Remember only the original policy
    /// ceiling; it cannot authorize a request until a concrete, unprotected field is verified.
    @MainActor static func capture(for target: InsertionTarget?, configuration: DictationConfiguration) -> Self {
        guard let target else { return .init() }
        if target.focusedElement == nil, target.setupTextTarget == nil, target.processIdentifier != getpid() {
            return consent(for: target, configuration: configuration)
        }
        return current(for: target, configuration: configuration)
    }

    @MainActor static func current(for target: InsertionTarget?, configuration: DictationConfiguration,
                                   purpose: TextModelPurpose = .repair,
                                   availability: AppleIntelligenceAvailability = FoundationModelsRepairer.availability,
                                   resolve: @MainActor (InsertionTarget) -> AXUIElement? = { $0.resolvedFocusedElement() },
                                   isUnprotected: @MainActor (AXUIElement) -> Bool = hasUnprotectedSubrole) -> Self {
        let allowed = consent(for: target, configuration: configuration, purpose: purpose, availability: availability)
        guard allowed != .init(), let target else { return .init() }
        if let setup = target.setupTextTarget {
            guard setup.isStillFocused else { return .init() }
        } else {
            guard let verified = resolve(target), isUnprotected(verified) else { return .init() }
        }
        return allowed
    }

    @MainActor static func hasUnprotectedSubrole(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.1) == .success && Accessibility.isUnprotectedEditor(element)
    }
}
