import Foundation
import TextProcessing

struct CloudModel: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var title: String
    var vendor: String?
    var created: TimeInterval?
}

enum CloudModelCatalog {
    struct Page: Decodable {
        struct Entry: Decodable {
            struct Architecture: Decodable { let output_modalities: [String]? }
            let id: String
            let display_name: String?
            let name: String?
            let created: TimeInterval?
            let architecture: Architecture?
            let expiration_date: String?
        }
        let data: [Entry]
        let has_more: Bool?
        let last_id: String?
    }

    static func parse(_ page: Page, provider: CloudRepairProvider, today: String) -> [CloudModel] {
        let excludedFamilies = ["embed", "whisper", "tts", "transcribe", "audio", "realtime", "image",
                                "dall-e", "sora", "moderation", "rerank", "search", "babbage", "davinci"]
        let models = page.data.compactMap { entry -> CloudModel? in
            guard !entry.id.isEmpty else { return nil }
            var model = CloudModel(id: entry.id, title: entry.id, created: entry.created)
            switch provider {
            case .openai, .custom:
                guard !excludedFamilies.contains(where: entry.id.lowercased().contains) else { return nil }
            case .anthropic:
                model.title = entry.display_name ?? entry.id
            case .openrouter:
                guard entry.architecture?.output_modalities?.contains("text") == true, !entry.id.hasSuffix(":batch"),
                      entry.expiration_date.map({ $0 >= today }) ?? true else { return nil }
                let name = entry.name ?? entry.id
                if let separator = name.range(of: ": ") {
                    model.vendor = String(name[..<separator.lowerBound])
                    model.title = String(name[separator.upperBound...])
                } else {
                    model.vendor = entry.id.components(separatedBy: "/").first
                    model.title = name
                }
            }
            return model
        }
        return provider == .openai || provider == .openrouter
            ? models.sorted { ($0.created ?? 0) > ($1.created ?? 0) } : models
    }

    static func fetch(endpoint: RepairEndpoint, key: String?, session: URLSession,
                      mayLoad: @MainActor @Sendable () -> Bool) async throws -> [CloudModel] {
        var request = endpoint.request(path: "models", key: key, timeout: 10)
        var models: [CloudModel] = [], seenIDs = Set<String>(), cursors = Set<String>()
        let today = String(Date().ISO8601Format().prefix(10))
        let firstURL = request.url!
        var cursor: String?
        repeat {
            if endpoint.provider == .anthropic {
                var query = [URLQueryItem(name: "limit", value: "1000")]
                if let cursor { query.append(.init(name: "after_id", value: cursor)) }
                request.url = firstURL.appending(queryItems: query)
            }
            guard await mayLoad() else { throw CancellationError() }
            try Task.checkCancellation()
            let (data, response) = try await session.data(for: request, delegate: CloudRepairClient.redirectDelegate)
            guard let response = response as? HTTPURLResponse else { throw TranscriptRepairFailure.invalidResponse }
            guard (200..<300).contains(response.statusCode) else { throw TranscriptRepairFailure.http(response.statusCode) }
            let page = try JSONDecoder().decode(Page.self, from: data)
            models += parse(page, provider: endpoint.provider, today: today).filter { seenIDs.insert($0.id).inserted }
            cursor = nil
            if endpoint.provider == .anthropic && page.has_more == true {
                guard let next = page.last_id, !next.isEmpty, cursors.insert(next).inserted else { throw TranscriptRepairFailure.invalidResponse }
                cursor = next
            }
        } while cursor != nil
        return models
    }
}

/// Model catalogs and key status for every configured provider endpoint, plus the problems each task has met at run
/// time. Catalogs belong to endpoints, so both task menus list the same models and one refresh serves both.
@MainActor final class CloudModelCatalogStore: ObservableObject {
    enum Status { case idle, needsKey, unreadableKey, loading, loaded, failed, rejected, unlisted }
    enum Problem { case rejectedKey, missingModel }
    struct Cached: Codable {
        let models: [CloudModel]
        let loadedAt: Date
        let baseURL: URL
    }

    struct State: Equatable {
        var status = Status.idle
        var location: RepairCredentialLocation?
        var problem: Problem?
    }

    /// A task's current endpoint and the failures its requests reported.
    private struct Route {
        let endpoint: RepairEndpoint
        var problem: Problem?
        var consecutiveFailure: Problem?
    }

    @Published private var providers: [RepairEndpoint: State] = [:]
    @Published private var routes: [TextModelPurpose: Route] = [:]
    @Published private var cache: [String: Cached]
    private let fileURL: URL?
    let secrets: any RepairSecretStoring
    let session: URLSession
    private struct Load {
        let identifier: UUID
        let task: Task<Void, Never>
    }
    private var loads: [RepairEndpoint: Load] = [:]
    /// Where each account's key is saved, as last read. Reading it queries Keychain and the key file on the main thread,
    /// so a Settings window that becomes key or a tab that appears reuses the answer. Saving or removing a key through
    /// `credentialChanged` reads it again; an unreadable key is never remembered.
    private var credentialLocations: [RepairCredentialAccount: RepairCredentialLocation?] = [:]

    static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.exgota.LocalDictation")
            .appendingPathComponent("CloudModelCatalogs.json")
    }

    init(fileURL: URL? = cacheURL, secrets: any RepairSecretStoring = KeychainSecretStore(),
         session: URLSession = CloudRepairClient.repairSession) {
        self.fileURL = fileURL
        self.secrets = secrets
        self.session = session
        cache = fileURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: Cached].self, from: $0) } ?? [:]
    }

    /// The task's endpoint status with the task's own run-time problem, or an idle state when the task uses no cloud model.
    func state(for purpose: TextModelPurpose) -> State {
        guard let route = routes[purpose] else { return State() }
        var state = providers[route.endpoint] ?? State()
        if let problem = route.problem { state.problem = problem }
        return state
    }

    /// The endpoint's key and catalog status. A rejection reported by either task marks the key.
    func state(for endpoint: RepairEndpoint) -> State {
        var state = providers[endpoint] ?? State()
        if routes.values.contains(where: { $0.endpoint == endpoint && $0.problem == .rejectedKey }) { state.problem = .rejectedKey }
        return state
    }

    func models(for endpoint: RepairEndpoint?) -> [CloudModel]? {
        endpoint.flatMap { cachedCatalog(for: $0)?.models }
    }

    private func cacheKey(for endpoint: RepairEndpoint) -> String {
        endpoint.account.rawValue + "\n" + endpoint.baseURL.absoluteString
    }

    private func cachedCatalog(for endpoint: RepairEndpoint) -> Cached? {
        // Older caches stored one value per credential account; the two features can use different paths.
        let saved = cache[cacheKey(for: endpoint)] ?? cache[endpoint.account.rawValue]
        return saved?.baseURL == endpoint.baseURL ? saved : nil
    }

    func reset(_ purpose: TextModelPurpose) {
        if routes[purpose] != nil { routes[purpose] = nil }
    }

    func clearFailures(_ purpose: TextModelPurpose) {
        routes[purpose]?.consecutiveFailure = nil
        routes[purpose]?.problem = nil
    }

    func record(_ failure: TranscriptRepairFailure?, for repair: TextRepairConfiguration, in settings: DictationSettings,
                test: Bool = false, purpose: TextModelPurpose = .repair) {
        guard !settings.configuration.modelProcessingRestricted, settings.configuration[keyPath: purpose.configuration] == repair,
              repair.mode == .cloud, let endpoint = repair.endpoint else { return }
        if failure == nil {
            clearFailures(purpose)
            // A successful request proves the key works, whatever an earlier catalog request said.
            if providers[endpoint]?.status == .rejected {
                providers[endpoint]?.status = cachedCatalog(for: endpoint) == nil ? .idle : .loaded
                providers[endpoint]?.problem = nil
            }
            return
        }
        let candidate: Problem?
        switch failure {
        case .http(401), .http(403): candidate = .rejectedKey
        case .http(404): candidate = .missingModel
        default: candidate = nil
        }
        var route = routes[purpose].flatMap { $0.endpoint == endpoint ? $0 : nil } ?? Route(endpoint: endpoint)
        if let candidate, test || route.consecutiveFailure == candidate { route.problem = candidate }
        route.consecutiveFailure = candidate
        routes[purpose] = route
        if candidate == .missingModel && !test && providers[endpoint]?.status != .loading { load(settings, force: true, purpose: purpose) }
    }

    /// Follows the task's current endpoint and loads its catalog when it has none from the last day.
    func load(_ settings: DictationSettings, force: Bool = false, purpose: TextModelPurpose = .repair) {
        let repair = settings.configuration[keyPath: purpose.configuration]
        guard !settings.configuration.modelProcessingRestricted, repair.mode == .cloud, let endpoint = repair.endpoint
        else { reset(purpose); return }
        if routes[purpose]?.endpoint != endpoint { routes[purpose] = Route(endpoint: endpoint) }
        load(endpoint, in: settings, force: force)
    }

    /// Reads which providers have saved keys and loads the catalog of every provider listed under Provider keys,
    /// so a key saved by an earlier version shows as saved without being entered again.
    func refresh(_ settings: DictationSettings, force: Bool = false) {
        for purpose in TextModelPurpose.allCases { load(settings, purpose: purpose) }
        guard !settings.configuration.modelProcessingRestricted else { return }
        let builtIns = [CloudRepairProvider.anthropic, .openai, .openrouter].compactMap { $0.endpoint() }
        for endpoint in builtIns + settings.configuration.customServerEndpoints { load(endpoint, in: settings, force: force) }
    }

    /// Loads one endpoint's catalog. A provider without a saved key only has its key status read; nothing is sent.
    func load(_ endpoint: RepairEndpoint, in settings: DictationSettings, force: Bool = false) {
        guard !settings.configuration.modelProcessingRestricted else { return }
        var state = providers[endpoint] ?? State()
        do { state.location = try credentialLocation(for: endpoint.account) }
        catch { cancel(endpoint); setState(State(status: .unreadableKey), for: endpoint); return }
        guard endpoint.provider == .custom || state.location != nil
        else { cancel(endpoint); setState(State(status: .needsKey), for: endpoint); return }
        if !force {
            if loads[endpoint] != nil { return }
            if let saved = cachedCatalog(for: endpoint), Date().timeIntervalSince(saved.loadedAt) < 86_400 {
                if [.idle, .needsKey, .unreadableKey].contains(state.status) { state.status = .loaded }
                setState(state, for: endpoint)
                return
            }
        }
        loads[endpoint]?.task.cancel()
        let identifier = UUID()
        state.status = .loading
        providers[endpoint] = state
        let task = Task {
            defer { if loads[endpoint]?.identifier == identifier { loads[endpoint] = nil } }
            let permitted: @MainActor @Sendable () -> Bool = { [self, settings] in
                loads[endpoint]?.identifier == identifier && !settings.configuration.modelProcessingRestricted
            }
            guard permitted() else { return }
            do {
                let key = try secrets.key(for: endpoint.account)
                guard key?.isEmpty == false || endpoint.provider == .custom else {
                    providers[endpoint]?.status = .needsKey
                    return
                }
                let models = try await CloudModelCatalog.fetch(endpoint: endpoint, key: key, session: session, mayLoad: permitted)
                guard permitted() else { return }
                cache[cacheKey(for: endpoint)] = Cached(models: models, loadedAt: Date(), baseURL: endpoint.baseURL)
                persist()
                providers[endpoint]?.status = .loaded
                providers[endpoint]?.problem = nil
                for (purpose, route) in routes where route.endpoint == endpoint && route.problem == .rejectedKey { clearFailures(purpose) }
            } catch {
                guard permitted() else { return }
                switch error {
                case TranscriptRepairFailure.http(401), TranscriptRepairFailure.http(403):
                    providers[endpoint]?.status = .rejected
                    providers[endpoint]?.problem = .rejectedKey
                case TranscriptRepairFailure.http(404) where endpoint.provider == .custom:
                    cache[cacheKey(for: endpoint)] = nil
                    if cache[endpoint.account.rawValue]?.baseURL == endpoint.baseURL { cache[endpoint.account.rawValue] = nil }
                    persist()
                    providers[endpoint]?.status = .unlisted
                default: providers[endpoint]?.status = .failed
                }
            }
        }
        loads[endpoint] = Load(identifier: identifier, task: task)
    }

    private func cancel(_ endpoint: RepairEndpoint) {
        loads.removeValue(forKey: endpoint)?.task.cancel()
    }

    /// Publishes a provider's state only when it changed, so a repeated refresh does not redraw Settings.
    private func setState(_ state: State, for endpoint: RepairEndpoint) {
        if providers[endpoint] != state { providers[endpoint] = state }
    }

    private func credentialLocation(for account: RepairCredentialAccount) throws -> RepairCredentialLocation? {
        if let known = credentialLocations[account] { return known }
        let location = try secrets.location(for: account)
        credentialLocations[account] = .some(location)
        return location
    }

    /// Forgets every remembered key location, so the next load reads Keychain and the key files again.
    func discardCredentialLocations() {
        credentialLocations.removeAll()
    }

    /// Both features share one credential for the provider account. Discard stale state for every endpoint on it, then
    /// read the key again and, unless it was removed, load the catalogs again.
    func credentialChanged(for account: RepairCredentialAccount, in settings: DictationSettings, removed: Bool = false) {
        credentialLocations[account] = nil
        if removed {
            cache = cache.filter { $0.key != account.rawValue && !$0.key.hasPrefix(account.rawValue + "\n") }
            persist()
        }
        for endpoint in Array(providers.keys) + Array(loads.keys) where endpoint.account == account {
            cancel(endpoint)
            providers[endpoint] = nil
        }
        for (purpose, route) in routes where route.endpoint.account == account { clearFailures(purpose) }
        let builtIns = [CloudRepairProvider.anthropic, .openai, .openrouter].compactMap { $0.endpoint() }
        let routed = TextModelPurpose.allCases.compactMap { settings.configuration[keyPath: $0.configuration].endpoint }
        var endpoints: [RepairEndpoint] = []
        for endpoint in builtIns + settings.configuration.customServerEndpoints + routed
        where endpoint.account == account && !endpoints.contains(endpoint) { endpoints.append(endpoint) }
        for endpoint in endpoints {
            if removed && endpoint.provider != .custom { providers[endpoint] = State(status: .needsKey) }
            else { load(endpoint, in: settings, force: !removed) }
        }
    }

    /// Forgets a custom server's catalog and status after it is removed from Provider keys.
    func forget(_ endpoint: RepairEndpoint) {
        cancel(endpoint)
        providers[endpoint] = nil
        cache[cacheKey(for: endpoint)] = nil
        persist()
    }

    private func persist() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: fileURL, options: .atomic)
        } catch { dictationLog.notice("Model catalog cache could not be saved") }
    }
}
