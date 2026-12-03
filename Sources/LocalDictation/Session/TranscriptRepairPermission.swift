import AppKit
import Carbon.HIToolbox
import TextProcessing

/// Consent and target protection apply both when speech is captured and when a repair is attempted.
struct TranscriptRepairPermission: Equatable {
    var local = false
    struct Destination: Equatable, Sendable {
        let endpoint: RepairEndpoint
        let modelPreference: String
    }
    var cloud: Destination?

    func intersection(with other: Self) -> Self {
        .init(local: local && other.local, cloud: cloud == other.cloud ? cloud : nil)
    }

    @MainActor static func context(for target: InsertionTarget, configuration: DictationConfiguration) -> TranscriptRepairContext {
        .init(bundleIdentifier: target.bundleIdentifier, profile: configuration.profiles.profile(forBundleIdentifier: target.bundleIdentifier),
              wasSecure: target.wasSecure, secureInput: IsSecureEventInputEnabled(),
              excludedApplications: configuration.textRepair.excludedApplications)
    }

    @MainActor static func consent(for target: InsertionTarget?, configuration: DictationConfiguration,
                                   availability: AppleIntelligenceAvailability = FoundationModelsRepairer.availability) -> Self {
        guard let target, context(for: target, configuration: configuration).permitsRepair else { return .init() }
        let settings = configuration.textRepair
        switch settings.mode {
        case .off: return .init()
        case .appleIntelligence: return .init(local: availability != .unsupported)
        case .cloud:
            return .init(local: settings.offlineFallback && availability != .unsupported,
                         cloud: settings.endpoint.map { Destination(endpoint: $0, modelPreference: settings.modelID) })
        }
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
                                   resolve: @MainActor (InsertionTarget) -> AXUIElement? = { $0.resolvedFocusedElement() },
                                   isUnprotected: @MainActor (AXUIElement) -> Bool = hasUnprotectedSubrole) -> Self {
        let allowed = consent(for: target, configuration: configuration)
        guard allowed != .init(), let target else { return .init() }
        if let setup = target.setupTextTarget {
            guard setup.isStillFocused else { return .init() }
        } else {
            guard let verified = resolve(target), isUnprotected(verified) else { return .init() }
        }
        return allowed
    }

    @MainActor private static func hasUnprotectedSubrole(_ element: AXUIElement) -> Bool {
        guard AXUIElementSetMessagingTimeout(element, 0.1) == .success,
              let role = Accessibility.string(element, kAXRoleAttribute) else { return false }
        let editable = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role)
            || Accessibility.isSettable(element, kAXSelectedTextAttribute)
        guard editable else { return false }
        var subrole: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) {
        case .success:
            guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return false }
        case .attributeUnsupported, .noValue: break
        default: return false
        }
        return !IsSecureEventInputEnabled()
    }
}
