import Foundation

enum TextRepairMode: String, Codable, CaseIterable, Sendable {
    case off, appleIntelligence, cloud

    var title: String {
        switch self {
        case .off: "Off"
        case .appleIntelligence: "Apple Intelligence"
        case .cloud: "Cloud"
        }
    }
}

enum AppleIntelligenceAvailability {
    case available, disabledInSystemSettings, preparing, unsupported
}

enum CloudRepairProvider: String, CaseIterable, Codable, Sendable {
    case openai, anthropic, openrouter, custom

    var shortName: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .openrouter: "OpenRouter"
        case .custom: "Custom"
        }
    }

    var displayName: String { self == .custom ? "Custom (OpenAI-compatible)" : shortName }

    var recommendedModel: String? {
        switch self {
        case .openai: "gpt-6-luna"
        case .anthropic: "claude-haiku-5-5"
        case .openrouter: "openai/gpt-6-luna"
        case .custom: nil
        }
    }

    func matchesRecommendedFamily(_ id: String) -> Bool {
        switch self {
        case .openai: id.wholeMatch(of: /^gpt-[0-9.]+-luna$/) != nil
        case .anthropic: id.wholeMatch(of: /^claude-haiku-[0-9-]+$/) != nil
        case .openrouter: id.wholeMatch(of: /^openai\/gpt-[0-9.]+-luna$/) != nil
        case .custom: false
        }
    }

    func endpoint(customURL: String = "") -> RepairEndpoint? {
        let url: URL?
        switch self {
        case .openai: url = URL(string: "https://api.openai.com/v1")
        case .anthropic: url = URL(string: "https://api.anthropic.com/v1")
        case .openrouter: url = URL(string: "https://openrouter.ai/api/v1")
        case .custom: url = try? RepairEndpoint.validate(customURL).get()
        }
        return url.map { RepairEndpoint(provider: self, baseURL: $0) }
    }
}

struct TextRepairConfiguration: Codable, Equatable, Sendable {
    var mode = TextRepairMode.appleIntelligence
    var offlineFallback = true
    var provider = CloudRepairProvider.openai
    var modelID = ""
    var baseURL = ""
    var excludedApplications: Set<String> = []
    var customTerms: [String] = []

    var endpoint: RepairEndpoint? { provider.endpoint(customURL: baseURL) }

    func resolvedModel(catalog: [CloudModel]?) -> String? {
        if !modelID.isEmpty { return modelID }
        guard let catalog else { return provider.recommendedModel }
        if provider == .custom { return catalog.count == 1 ? catalog[0].id : nil }
        if catalog.contains(where: { $0.id == provider.recommendedModel }) { return provider.recommendedModel }
        return catalog.first { provider.matchesRecommendedFamily($0.id) }?.id
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, offlineFallback, provider, modelID, baseURL, excludedApplications, customTerms
    }
    private enum LegacyKeys: String, CodingKey { case localEnabled, cloudEnabled, model }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            values.contains(key) ? try values.decode(T.self, forKey: key) : fallback
        }
        provider = try value(.provider, .openai)
        excludedApplications = try value(.excludedApplications, [])
        customTerms = try value(.customTerms, [])
        if values.contains(.mode) {
            mode = try values.decode(TextRepairMode.self, forKey: .mode)
            // A damaged cloud profile must never silently redirect to a different provider.
            if mode == .cloud { provider = try values.decode(CloudRepairProvider.self, forKey: .provider) }
            offlineFallback = try value(.offlineFallback, true)
            modelID = try value(.modelID, "").trimmingCharacters(in: .whitespacesAndNewlines)
            baseURL = try value(.baseURL, "")
        } else {
            let old = try decoder.container(keyedBy: LegacyKeys.self)
            let local = old.contains(.localEnabled) ? try old.decode(Bool.self, forKey: .localEnabled) : true
            let cloud = old.contains(.cloudEnabled) ? try old.decode(Bool.self, forKey: .cloudEnabled) : false
            let model = old.contains(.model) ? try old.decode(String.self, forKey: .model) : nil
            // Reproduce the old decoder's consent decision, including a model mismatch.
            let recognized = provider == .openai || provider == .anthropic
            let permitted = recognized && cloud && (model == nil || model == provider.recommendedModel)
            mode = permitted ? .cloud : (recognized && local ? .appleIntelligence : .off)
            offlineFallback = !permitted || local
        }
    }
}

enum SelectionEditMode: String, Codable, CaseIterable, Sendable {
    case followRepair, appleIntelligence, cloud

    var title: String {
        switch self {
        case .followRepair: "Same as Repair"
        case .appleIntelligence: "Apple Intelligence"
        case .cloud: "Cloud"
        }
    }
}

struct SelectionEditConfiguration: Codable, Equatable, Sendable {
    var mode: SelectionEditMode = .followRepair
    var offlineFallback = true
    var provider: CloudRepairProvider = .openai
    var modelID = ""
    var baseURL = ""

    var cloudConfiguration: TextRepairConfiguration {
        get {
            var configuration = TextRepairConfiguration()
            configuration.mode = mode == .cloud ? .cloud : .off
            configuration.offlineFallback = offlineFallback
            configuration.provider = provider
            configuration.modelID = modelID
            configuration.baseURL = baseURL
            return configuration
        }
        set {
            offlineFallback = newValue.offlineFallback
            provider = newValue.provider
            modelID = newValue.modelID
            baseURL = newValue.baseURL
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decodeIfPresent(SelectionEditMode.self, forKey: .mode) ?? .followRepair
        // Explicit cloud consent names the destination provider, as in the Repair settings.
        if mode == .cloud { provider = try values.decode(CloudRepairProvider.self, forKey: .provider) }
        else { provider = try values.decodeIfPresent(CloudRepairProvider.self, forKey: .provider) ?? .openai }
        offlineFallback = try values.decodeIfPresent(Bool.self, forKey: .offlineFallback) ?? true
        modelID = try values.decodeIfPresent(String.self, forKey: .modelID)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        baseURL = try values.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
    }
}

enum TextModelPurpose: CaseIterable, Sendable {
    case repair, selectionEdit

    var configuration: WritableKeyPath<DictationConfiguration, TextRepairConfiguration> {
        switch self {
        case .repair: \.textRepair
        case .selectionEdit: \.selectionEdit.cloudConfiguration
        }
    }
}
