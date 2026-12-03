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

    @Published private(set) var status = Status.idle
    @Published private(set) var location: RepairCredentialLocation?
    @Published private(set) var problem: Problem?
    @Published private var cache: [String: Cached]
    private let fileURL: URL?
    let secrets: any RepairSecretStoring
    let session: URLSession
    private var loadTask: Task<Void, Never>?
    private var generation = UUID()
    private var consecutiveFailure: Problem?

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
        guard let endpoint, let saved = cache[endpoint.account.rawValue], saved.baseURL == endpoint.baseURL else { return nil }
        return saved.models
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        generation = UUID()
        status = .idle
        location = nil
        clearFailures()
    }

    func clearFailures() {
        consecutiveFailure = nil
        problem = nil
    }

    func record(_ failure: TranscriptRepairFailure?, for repair: TextRepairConfiguration, in settings: DictationSettings, test: Bool = false) {
        guard settings.configuration.textRepair == repair, repair.mode == .cloud else { return }
        let candidate: Problem?
        switch failure {
        case .http(401), .http(403): candidate = .rejectedKey
        case .http(404): candidate = .missingModel
        default: candidate = nil
        }
        if failure == nil { clearFailures(); return }
        if let candidate, test || consecutiveFailure == candidate { problem = candidate }
        consecutiveFailure = candidate
        if candidate == .missingModel && !test && status != .loading { load(settings, force: true) }
    }

    func load(_ settings: DictationSettings, force: Bool = false) {
        let repair = settings.configuration.textRepair
        guard repair.mode == .cloud, let endpoint = repair.endpoint else { reset(); return }
        do { location = try secrets.location(for: endpoint.account) }
        catch { reset(); status = .unreadableKey; return }
        guard endpoint.provider == .custom || location != nil else { reset(); status = .needsKey; return }
        if !force {
            if loadTask != nil { return }
            if let saved = cache[endpoint.account.rawValue], saved.baseURL == endpoint.baseURL,
               Date().timeIntervalSince(saved.loadedAt) < 86_400 {
                if status == .idle { status = .loaded }
                return
            }
        }
        loadTask?.cancel()
        let id = UUID()
        generation = id
        status = .loading
        loadTask = Task {
            defer { if generation == id { loadTask = nil } }
            let permitted: @MainActor @Sendable () -> Bool = { [self, settings] in
                let current = settings.configuration.textRepair
                return generation == id && current.mode == .cloud && current.endpoint == endpoint
            }
            guard permitted() else { return }
            do {
                let key = try secrets.key(for: endpoint.account)
                guard key?.isEmpty == false || endpoint.provider == .custom else { status = .needsKey; return }
                let models = try await CloudModelCatalog.fetch(endpoint: endpoint, key: key, session: session, mayLoad: permitted)
                guard permitted() else { return }
                cache[endpoint.account.rawValue] = Cached(models: models, loadedAt: Date(), baseURL: endpoint.baseURL)
                persist()
                status = .loaded
                if problem == .rejectedKey { clearFailures() }
            } catch {
                guard permitted() else { return }
                switch error {
                case TranscriptRepairFailure.http(401), TranscriptRepairFailure.http(403):
                    status = .rejected
                    problem = .rejectedKey
                case TranscriptRepairFailure.http(404) where endpoint.provider == .custom:
                    cache[endpoint.account.rawValue] = nil
                    persist()
                    status = .unlisted
                default: status = .failed
                }
            }
        }
    }

    func removeCatalog(for account: RepairCredentialAccount) {
        reset()
        cache[account.rawValue] = nil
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
