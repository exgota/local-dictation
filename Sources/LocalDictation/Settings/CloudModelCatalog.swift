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

@MainActor final class CloudModelCatalogStore: ObservableObject {
    enum Status { case idle, needsKey, unreadableKey, loading, loaded, failed, rejected, unlisted }
    enum Problem { case rejectedKey, missingModel }
    struct Cached: Codable {
        let models: [CloudModel]
        let loadedAt: Date
        let baseURL: URL
    }

    struct State {
        var status = Status.idle
        var location: RepairCredentialLocation?
        var problem: Problem?
        fileprivate var consecutiveFailure: Problem?
    }

    @Published private var states: [TextModelPurpose: State] = [:]
    func state(for purpose: TextModelPurpose) -> State { states[purpose] ?? State() }
    @Published private var cache: [String: Cached]
    private let fileURL: URL?
    let secrets: any RepairSecretStoring
    let session: URLSession
    private struct Load {
        let identifier: UUID
        let task: Task<Void, Never>
    }
    private var loads: [TextModelPurpose: Load] = [:]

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
        loads.removeValue(forKey: purpose)?.task.cancel()
        states[purpose] = nil
    }

    func clearFailures(_ purpose: TextModelPurpose) {
        states[purpose]?.consecutiveFailure = nil
        states[purpose]?.problem = nil
    }

    func record(_ failure: TranscriptRepairFailure?, for repair: TextRepairConfiguration, in settings: DictationSettings,
                test: Bool = false, purpose: TextModelPurpose = .repair) {
        guard !settings.configuration.modelProcessingRestricted,
              settings.configuration[keyPath: purpose.configuration] == repair, repair.mode == .cloud else { return }
        let candidate: Problem?
        switch failure {
        case .http(401), .http(403): candidate = .rejectedKey
        case .http(404): candidate = .missingModel
        default: candidate = nil
        }
        if failure == nil { clearFailures(purpose); return }
        var state = state(for: purpose)
        if let candidate, test || state.consecutiveFailure == candidate { state.problem = candidate }
        state.consecutiveFailure = candidate
        states[purpose] = state
        if candidate == .missingModel && !test && state.status != .loading { load(settings, force: true, purpose: purpose) }
    }

    func load(_ settings: DictationSettings, force: Bool = false, purpose: TextModelPurpose = .repair) {
        let repair = settings.configuration[keyPath: purpose.configuration]
        guard !settings.configuration.modelProcessingRestricted, repair.mode == .cloud, let endpoint = repair.endpoint
        else { reset(purpose); return }

        var state = state(for: purpose)
        do { state.location = try secrets.location(for: endpoint.account) }
        catch { reset(purpose); states[purpose] = State(status: .unreadableKey); return }
        guard endpoint.provider == .custom || state.location != nil
        else { reset(purpose); states[purpose] = State(status: .needsKey); return }
        if !force {
            if loads[purpose] != nil { return }
            if let saved = cachedCatalog(for: endpoint),
               Date().timeIntervalSince(saved.loadedAt) < 86_400 {
                if state.status == .idle { state.status = .loaded }
                states[purpose] = state
                return
            }
        }
        loads[purpose]?.task.cancel()
        let identifier = UUID()
        state.status = .loading
        states[purpose] = state
        let task = Task {
            defer { if loads[purpose]?.identifier == identifier { loads[purpose] = nil } }
            let permitted: @MainActor @Sendable () -> Bool = { [self, settings] in
                let current = settings.configuration[keyPath: purpose.configuration]
                return loads[purpose]?.identifier == identifier && !settings.configuration.modelProcessingRestricted
                    && current.mode == .cloud && current.endpoint == endpoint
            }
            guard permitted() else { return }
            do {
                let key = try secrets.key(for: endpoint.account)
                guard key?.isEmpty == false || endpoint.provider == .custom else {
                    states[purpose]?.status = .needsKey
                    return
                }
                let models = try await CloudModelCatalog.fetch(endpoint: endpoint, key: key, session: session, mayLoad: permitted)
                guard permitted() else { return }
                cache[cacheKey(for: endpoint)] = Cached(models: models, loadedAt: Date(), baseURL: endpoint.baseURL)
                persist()
                states[purpose]?.status = .loaded
                if states[purpose]?.problem == .rejectedKey { clearFailures(purpose) }
            } catch {
                guard permitted() else { return }
                switch error {
                case TranscriptRepairFailure.http(401), TranscriptRepairFailure.http(403):
                    states[purpose]?.status = .rejected
                    states[purpose]?.problem = .rejectedKey
                case TranscriptRepairFailure.http(404) where endpoint.provider == .custom:
                    cache[cacheKey(for: endpoint)] = nil
                    if cache[endpoint.account.rawValue]?.baseURL == endpoint.baseURL { cache[endpoint.account.rawValue] = nil }
                    persist()
                    states[purpose]?.status = .unlisted
                default: states[purpose]?.status = .failed
                }
            }
        }
        loads[purpose] = Load(identifier: identifier, task: task)
    }

    /// Both features share one credential for the provider account. Discard stale connection state in both.
    func credentialChanged(for account: RepairCredentialAccount, in settings: DictationSettings, removed: Bool = false) {
        if removed {
            cache = cache.filter { $0.key != account.rawValue && !$0.key.hasPrefix(account.rawValue + "\n") }
            persist()
        }
        for purpose in TextModelPurpose.allCases {
            let configuration = settings.configuration[keyPath: purpose.configuration]
            guard configuration.mode == .cloud, configuration.endpoint?.account == account else { continue }
            reset(purpose)
            if removed && configuration.provider != .custom {
                states[purpose] = State(status: .needsKey)
            } else {
                load(settings, force: !removed, purpose: purpose)
            }
        }
    }

    private func persist() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: fileURL, options: .atomic)
        } catch { dictationLog.notice("Model catalog cache could not be saved") }
    }
}
