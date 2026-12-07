import Foundation

/// Where one AI task sends its text. A model route names its provider endpoint and model ID; an empty ID follows the
/// provider's recommendation, as `TextRepairConfiguration.modelID` does.
enum AIRoute: Hashable, Sendable {
    case off
    case appleIntelligence
    /// Edit selection only: use whatever Repair uses.
    case followRepair
    case model(RepairEndpoint, String)
    /// Cloud mode whose custom server URL cannot be used. It is shown, never chosen.
    case invalidServer
}

extension RepairEndpoint {
    /// The provider's name, or the host and port of a custom server.
    var displayName: String {
        guard provider == .custom else { return provider.shortName }
        let parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        return (parts?.host ?? baseURL.absoluteString) + (parts?.port.map { ":\($0)" } ?? "")
    }

    /// The configuration that follows this endpoint's recommendation, for resolving the automatic model.
    var automaticConfiguration: TextRepairConfiguration {
        var configuration = TextRepairConfiguration()
        configuration.mode = .cloud
        configuration.provider = provider
        if provider == .custom { configuration.baseURL = baseURL.absoluteString }
        return configuration
    }
}

/// One row of Provider keys: a provider with a saved key, a custom server, or a provider a task still routes to.
struct AIProviderEntry: Identifiable, Equatable {
    enum KeyStatus: Equatable {
        case saved(RepairCredentialLocation)
        case rejected
        case unreadable
        case missing

        var label: String {
            switch self {
            case .saved: "Saved"
            case .rejected: "Key rejected"
            case .unreadable: "Can’t read key"
            case .missing: "No key"
            }
        }
    }

    let endpoint: RepairEndpoint
    let usage: Set<TextModelPurpose>
    let key: KeyStatus
    var id: RepairEndpoint { endpoint }

    var usageLabel: String {
        switch (usage.contains(.repair), usage.contains(.selectionEdit)) {
        case (true, true): "Repair & Edit selection"
        case (true, false): "Repair"
        case (false, true): "Edit selection"
        case (false, false): "Not in use"
        }
    }

    var statusLabel: String { key.label }

    /// Anthropic, OpenAI and OpenRouter in alphabetical order, then custom servers by host.
    static func entries(configuration: DictationConfiguration,
                        state: (RepairEndpoint) -> CloudModelCatalogStore.State) -> [Self] {
        let builtIns = [CloudRepairProvider.anthropic, .openai, .openrouter].compactMap { $0.endpoint() }
        return (builtIns + configuration.customServerEndpoints).compactMap { endpoint in
            let usage = Set(TextModelPurpose.allCases.filter { configuration.destination(for: $0) == endpoint })
            let current = state(endpoint)
            let key: KeyStatus
            if current.status == .unreadableKey { key = .unreadable }
            else if current.problem == .rejectedKey || current.status == .rejected { key = .rejected }
            else if let location = current.location { key = .saved(location) }
            else { key = .missing }
            guard endpoint.provider == .custom || key != .missing || !usage.isEmpty else { return nil }
            return Self(endpoint: endpoint, usage: usage, key: key)
        }
    }
}

/// The models one provider offers in a task's menu: a few directly under the provider's name, the rest in a submenu.
struct AIModelMenu: Equatable {
    struct Group: Equatable {
        let title: String
        let models: [CloudModel]
    }

    /// The automatic choice, or nil when the provider names none and lists more than one model.
    let recommended: CloudModel?
    let inline: [CloudModel]
    /// The More Models submenu: OpenRouter by vendor, other providers as one untitled group.
    let more: [Group]

    /// Models directly under the provider's name, the recommended one included.
    static let topLevelLimit = 3
    /// Providers listing this many models or fewer show all of them directly, rather than a submenu of one.
    static let flatLimit = 4

    /// `selected` is the model the task resolves to now, kept visible even when the catalog no longer lists it.
    static func make(for endpoint: RepairEndpoint, catalog: [CloudModel]?, selected: String?) -> Self {
        let recommendedID = endpoint.automaticConfiguration.resolvedModel(catalog: catalog)
        func model(_ id: String) -> CloudModel { catalog?.first { $0.id == id } ?? CloudModel(id: id, title: id) }
        let recommended = recommendedID.map(model)
        var inline: [CloudModel] = []
        if let selected, selected != recommendedID { inline.append(model(selected)) }
        guard let catalog else { return Self(recommended: recommended, inline: inline, more: []) }
        let remaining = catalog.filter { $0.id != recommendedID && $0.id != selected }
        if endpoint.provider != .openrouter && catalog.count <= flatLimit {
            return Self(recommended: recommended, inline: inline + remaining, more: [])
        }
        let shown = endpoint.provider == .openrouter ? [] : Array(remaining.prefix(max(0, topLevelLimit - (recommended == nil ? 0 : 1) - inline.count)))
        inline += shown
        let rest = remaining.filter { model in !shown.contains { $0.id == model.id } }
        guard !rest.isEmpty else { return Self(recommended: recommended, inline: inline, more: []) }
        if endpoint.provider == .openrouter {
            let vendors = Dictionary(grouping: rest) { $0.vendor ?? $0.id.components(separatedBy: "/").first ?? $0.id }
            let groups = vendors.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { Group(title: $0, models: vendors[$0] ?? []) }
            return Self(recommended: recommended, inline: inline, more: groups)
        }
        return Self(recommended: recommended, inline: inline, more: [Group(title: "", models: rest)])
    }
}

extension DictationConfiguration {
    func route(for purpose: TextModelPurpose) -> AIRoute {
        func route(_ configuration: TextRepairConfiguration) -> AIRoute {
            switch configuration.mode {
            case .off: .off
            case .appleIntelligence: .appleIntelligence
            case .cloud: configuration.endpoint.map { .model($0, configuration.modelID) } ?? .invalidServer
            }
        }
        switch purpose {
        case .repair: return route(textRepair)
        case .selectionEdit:
            switch selectionEdit.mode {
            case .followRepair: return .followRepair
            case .appleIntelligence: return .appleIntelligence
            case .cloud: return route(selectionEdit.cloudConfiguration)
            }
        }
    }

    /// The provider that receives the task's text, following Same as Repair. Nil when the text stays on this Mac.
    func destination(for purpose: TextModelPurpose) -> RepairEndpoint? {
        switch route(for: purpose) {
        case .model(let endpoint, _): endpoint
        case .followRepair: destination(for: .repair)
        case .off, .appleIntelligence, .invalidServer: nil
        }
    }

    /// Points the task at `route`. A custom server the tasks used until now stays listed under Provider keys.
    mutating func setRoute(_ route: AIRoute, for purpose: TextModelPurpose) {
        rememberCustomServers()
        switch (purpose, route) {
        case (.repair, .off), (.repair, .followRepair): textRepair.mode = .off
        case (.repair, .appleIntelligence): textRepair.mode = .appleIntelligence
        case (.selectionEdit, .off), (.selectionEdit, .followRepair): selectionEdit.mode = .followRepair
        case (.selectionEdit, .appleIntelligence): selectionEdit.mode = .appleIntelligence
        case (_, .model(let endpoint, let modelID)):
            var configuration = self[keyPath: purpose.configuration]
            configuration.mode = .cloud
            configuration.provider = endpoint.provider
            if endpoint.provider == .custom { configuration.baseURL = endpoint.baseURL.absoluteString }
            configuration.modelID = modelID
            self[keyPath: purpose.configuration] = configuration
            if purpose == .selectionEdit { selectionEdit.mode = .cloud }
        case (_, .invalidServer): break
        }
    }

    /// Custom servers in `customServers` and in use by a task, once each, by host.
    var customServerEndpoints: [RepairEndpoint] {
        var endpoints: [RepairEndpoint] = []
        let routed = TextModelPurpose.allCases.compactMap { purpose -> RepairEndpoint? in
            guard case .model(let endpoint, _) = route(for: purpose), endpoint.provider == .custom else { return nil }
            return endpoint
        }
        for endpoint in customServers.compactMap({ CloudRepairProvider.custom.endpoint(customURL: $0) }) + routed
        where !endpoints.contains(endpoint) { endpoints.append(endpoint) }
        return endpoints.sorted { $0.baseURL.absoluteString.localizedStandardCompare($1.baseURL.absoluteString) == .orderedAscending }
    }

    /// Lists every custom server a task uses, so choosing another route does not make it disappear.
    mutating func rememberCustomServers() {
        for endpoint in customServerEndpoints where !customServers.contains(where: { CloudRepairProvider.custom.endpoint(customURL: $0) == endpoint }) {
            customServers.append(endpoint.baseURL.absoluteString)
        }
    }

    /// Adds a custom server under Provider keys. Returns false when the URL cannot be used.
    @discardableResult mutating func addCustomServer(_ url: String) -> Bool {
        guard let endpoint = CloudRepairProvider.custom.endpoint(customURL: url) else { return false }
        rememberCustomServers()
        if !customServers.contains(where: { CloudRepairProvider.custom.endpoint(customURL: $0) == endpoint }) {
            customServers.append(endpoint.baseURL.absoluteString)
        }
        return true
    }

    /// Moves a custom server to a new URL, with every task that uses it. Returns false when the URL cannot be used.
    @discardableResult mutating func replaceCustomServer(_ endpoint: RepairEndpoint, with url: String) -> Bool {
        guard endpoint.provider == .custom, let replacement = CloudRepairProvider.custom.endpoint(customURL: url) else { return false }
        rememberCustomServers()
        customServers = customServers.map {
            CloudRepairProvider.custom.endpoint(customURL: $0) == endpoint ? replacement.baseURL.absoluteString : $0
        }
        var seen = Set<String>()
        customServers = customServers.filter { seen.insert($0).inserted }
        for purpose in TextModelPurpose.allCases {
            if case .model(endpoint, _) = route(for: purpose) {
                self[keyPath: purpose.configuration].baseURL = replacement.baseURL.absoluteString
                self[keyPath: purpose.configuration].modelID = ""
            }
        }
        return true
    }

    /// Removes `endpoint` from Provider keys. Each task that sent text to it moves to Apple Intelligence, or to Off
    /// (Same as Repair for Edit selection) where Apple Intelligence can't run, so no task is left pointing at a
    /// provider without a key. Returns the tasks whose own setting changed.
    @discardableResult mutating func removeProvider(_ endpoint: RepairEndpoint, availability: AppleIntelligenceAvailability) -> [TextModelPurpose] {
        let local = Self.mayChooseAppleIntelligence(availability)
        var moved: [TextModelPurpose] = []
        if case .model(endpoint, _) = route(for: .repair) {
            textRepair.mode = local ? .appleIntelligence : .off
            moved.append(.repair)
        }
        if case .model(endpoint, _) = route(for: .selectionEdit) {
            selectionEdit.mode = local ? .appleIntelligence : .followRepair
            moved.append(.selectionEdit)
        }
        rememberCustomServers()
        customServers.removeAll { CloudRepairProvider.custom.endpoint(customURL: $0) == endpoint }
        return moved
    }

    /// Whether another listed provider still uses the credential stored for `account`, as custom servers on one origin do.
    func usesCredential(_ account: RepairCredentialAccount) -> Bool {
        if case .custom = account { return customServerEndpoints.contains { $0.account == account } }
        return TextModelPurpose.allCases.contains { destination(for: $0)?.account == account }
    }

    static func mayChooseAppleIntelligence(_ availability: AppleIntelligenceAvailability) -> Bool {
        availability == .available || availability == .preparing
    }

    /// What leaves this Mac, for under the task menus.
    var privacySummary: String { privacySentences.joined(separator: " ") }

    /// The privacy summary one sentence at a time, so each can take its own line.
    var privacySentences: [String] {
        if modelProcessingRestricted { return ["Repair and Edit selection are paused until settings.json can be read."] }
        let repair = destination(for: .repair), selection = destination(for: .selectionEdit)
        let audio = "Audio stays on this Mac."
        switch (repair, selection) {
        case (nil, nil): return ["Everything stays on this Mac."]
        case (let repair?, nil): return [audio, "Dictated text goes to \(repair.displayName)."]
        case (nil, let selection?): return [audio, "Selected text goes to \(selection.displayName)."]
        case (let repair?, let selection?) where repair == selection:
            return [audio, "Dictated and selected text go to \(repair.displayName)."]
        case (let repair?, let selection?):
            return [audio, "Dictated text goes to \(repair.displayName), selected text to \(selection.displayName)."]
        }
    }
}
