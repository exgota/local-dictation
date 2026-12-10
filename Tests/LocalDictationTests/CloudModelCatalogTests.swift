import Foundation
import TextProcessing
import XCTest
@testable import LocalDictation

final class CloudModelCatalogTests: XCTestCase {
    private func parse(_ json: String, _ provider: CloudRepairProvider) throws -> [CloudModel] {
        let page = try JSONDecoder().decode(CloudModelCatalog.Page.self, from: Data(json.utf8))
        return CloudModelCatalog.parse(page, provider: provider, today: "2026-12-03")
    }

    func testPlainHTTPIsRestrictedToLoopbackAndRejectsAmbiguousAuthorities() throws {
        for host in ["localhost", "LOCALHOST", "127.0.0.1", "127.1.2.3", "[::1]"] {
            XCTAssertNoThrow(try RepairEndpoint.validate("http://" + host + ":8000/v1").get(), host)
            XCTAssertNoThrow(try RepairEndpoint.validate("https://" + host + ":8000/v1").get(), host)
        }
        for host in ["studio", "studio.local", "192.168.1.20", "10.0.1.1", "172.31.1.2", "169.254.1.2", "[fd01::1]",
                     "[fe80::1]", "localhost.example.com", "example.localhost", "[::ffff:127.0.0.1]",
                     "example.com", "1.1.1.1", "[2606:4700:4700::1111]", "172.32.0.1", "0x7f000001", "2130706433"] {
            XCTAssertNoThrow(try RepairEndpoint.validate("https://" + host + "/v1").get(), host)
            XCTAssertEqual(RepairEndpoint.validate("http://" + host + "/v1"), .failure(.insecure), host)
        }
        for url in ["https:", "file:///tmp", "https://user:secret@example.com", "http://localhost?key=anything",
                    "http://localhost/#fragment", "http://localhost:99999", "http://localhost%2f.example.com"] {
            XCTAssertThrowsError(try RepairEndpoint.validate(url).get())
        }
        let url = try RepairEndpoint.validate("  HTTPS://EXAMPLE.COM:443/v1/chat/completions///  ").get()
        XCTAssertEqual(url.absoluteString, "https://example.com/v1")
        let encoded = try RepairEndpoint.validate("https://example.com/hosted%20models/a%2Fb/v1/chat/completions").get()
        XCTAssertEqual(encoded.absoluteString, "https://example.com/hosted%20models/a%2Fb/v1")
    }

    func testCredentialsAreScopedToTheNormalizedOriginAndSafeFileName() throws {
        let first = try XCTUnwrap(CloudRepairProvider.custom.endpoint(customURL: "https://EXAMPLE.com:443/v1"))
        let second = try XCTUnwrap(CloudRepairProvider.custom.endpoint(customURL: "https://example.com/api/v2"))
        let other = try XCTUnwrap(CloudRepairProvider.custom.endpoint(customURL: "https://example.com:444/v1"))
        XCTAssertEqual(first.account.rawValue, "custom|https://example.com")
        XCTAssertEqual(first.account, second.account)
        XCTAssertNotEqual(first.account, other.account)
        XCTAssertFalse(first.account.fileName.contains("/"))
        XCTAssertNotEqual(first.account.fileName, other.account.fileName)
    }

    func testParsingFiltersModelsAndRetainsVendorTitlesAndRecency() throws {
        let openai = #"{"data":[{"id":"old","created":1},{"id":"text-embedding-3","created":8},{"id":"new","created":5}]}"#
        XCTAssertEqual(try parse(openai, .openai).map(\.id), ["new", "old"])
        let local = #"{"object":"list","data":[{"id":"qwen:8b","object":"model"},{"id":"nomic-embed-text"}]}"#
        XCTAssertEqual(try parse(local, .custom).map(\.id), ["qwen:8b"])
        let router = """
            {"data":[
              {"id":"v/a","name":"Vendor: Alpha","created":2,"architecture":{"output_modalities":["text"]}},
              {"id":"w/b","name":"World: Beta","created":4,"architecture":{"output_modalities":["text","image"]}},
              {"id":"v/c:batch","architecture":{"output_modalities":["text"]}},
              {"id":"v/d","architecture":{"output_modalities":["image"]}},
              {"id":"v/e","architecture":{"output_modalities":["text"]},"expiration_date":"2026-10-31"}
            ]}
            """
        let parsed = try parse(router, .openrouter)
        XCTAssertEqual(parsed.map(\.id), ["w/b", "v/a"])
        XCTAssertEqual(parsed.map(\.vendor), ["World", "Vendor"])
        XCTAssertEqual(parsed.map(\.title), ["Beta", "Alpha"])
    }

    func testExplicitChoiceSurvivesRetirementAndAutomaticSelectionUsesNewestFastFamily() throws {
        var repair = TextRepairConfiguration()
        for (provider, newest, older): (CloudRepairProvider, String, String) in [
            (.openai, "gpt-7-luna", "gpt-6.1-luna"), (.anthropic, "claude-haiku-6-2", "claude-haiku-6-0"),
            (.openrouter, "openai/gpt-7-luna", "openai/gpt-6.1-luna")
        ] {
            repair.provider = provider
            repair.modelID = ""
            let shipped = try XCTUnwrap(provider.recommendedModel)
            let catalog = [CloudModel(id: newest, title: ""), .init(id: older, title: "")]
            XCTAssertEqual(repair.resolvedModel(catalog: nil), shipped)
            XCTAssertEqual(repair.resolvedModel(catalog: catalog + [.init(id: shipped, title: "")]), shipped)
            XCTAssertEqual(repair.resolvedModel(catalog: catalog), newest)
            XCTAssertNil(repair.resolvedModel(catalog: [.init(id: "unrelated", title: "")]))
            repair.modelID = "retired"
            XCTAssertEqual(repair.resolvedModel(catalog: catalog), "retired")
        }
        repair = TextRepairConfiguration()
        repair.provider = .custom
        XCTAssertNil(repair.resolvedModel(catalog: nil))
        let model = CloudModel(id: "only", title: "Only")
        XCTAssertEqual(repair.resolvedModel(catalog: [model]), "only")
        XCTAssertNil(repair.resolvedModel(catalog: [model, .init(id: "another", title: "")]))
    }

    private func fixture(_ replies: [RepairHTTPFixture.Reply]) -> (String, URLSession) {
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RepairHTTPFixture.self]
        let session = URLSession(configuration: configuration)
        RepairHTTPFixture.exchanges.withLock { $0[id] = .init(replies: replies) }
        addTeardownBlock {
            session.invalidateAndCancel()
            RepairHTTPFixture.exchanges.withLock { $0[id] = nil }
        }
        return (id, session)
    }

    func testAnthropicPaginationUsesReturnedCursorAndPreservesOrder() async throws {
        let (id, session) = fixture([
            .init(200, #"{"data":[{"id":"first","display_name":"First model"}],"has_more":true,"last_id":"first"}"#),
            .init(200, #"{"data":[{"id":"second","display_name":"Second model"}],"has_more":false}"#)
        ])
        let models = try await CloudModelCatalog.fetch(endpoint: CloudRepairProvider.anthropic.endpoint()!, key: id, session: session, mayLoad: { true })
        XCTAssertEqual(models.map(\.title), ["First model", "Second model"])
        let requests = RepairHTTPFixture.exchanges.withLock { $0[id]!.requests }
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.url?.query, "limit=1000&after_id=first")
        XCTAssertEqual(requests.first?.httpMethod, "GET")
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
    }

    @MainActor func testCatalogCacheFailureRejectionRemovalAndReloadAcrossLaunch() async throws {
        let (id, session) = fixture([.init(200, #"{"data":[{"id":"chosen","created":3}]}"#), .init(503), .init(401)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("catalog.json")
        let store = CloudModelCatalogStore(fileURL: cache, secrets: SyntheticRepairSecret(provider: .openai, value: id), session: session)
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"), modelCatalogs: store)
        let endpoint = settings.configuration.textRepair.endpoint
        store.load(settings)
        XCTAssertEqual(store.state(for: .repair).status, .idle)
        XCTAssertTrue(RepairHTTPFixture.exchanges.withLock { $0[id]!.requests.isEmpty })
        settings.configuration.textRepair.mode = .cloud
        store.load(settings)
        try await settle(store)
        XCTAssertEqual(store.state(for: .repair).status, .loaded)
        store.load(settings)
        XCTAssertEqual(RepairHTTPFixture.exchanges.withLock { $0[id]!.requests.count }, 1)
        XCTAssertEqual(CloudModelCatalogStore(fileURL: cache).models(for: endpoint)?.first?.id, "chosen")
        XCTAssertFalse(try String(contentsOf: cache, encoding: .utf8).contains(id))
        store.load(settings, force: true)
        try await settle(store)
        XCTAssertEqual(store.state(for: .repair).status, .failed)
        XCTAssertEqual(store.models(for: endpoint)?.first?.id, "chosen")
        store.load(settings, force: true)
        try await settle(store)
        XCTAssertEqual(store.state(for: .repair).status, .rejected)
        XCTAssertEqual(store.state(for: .repair).problem, .rejectedKey)
        store.credentialChanged(for: .openai, in: settings, removed: true)
        XCTAssertNil(CloudModelCatalogStore(fileURL: cache).models(for: endpoint))
    }

    @MainActor private func settle(_ store: CloudModelCatalogStore, purpose: TextModelPurpose = .repair) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while store.state(for: purpose).status == .loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotEqual(store.state(for: purpose).status, .loading)
    }

    @MainActor func testCustomCatalogsKeepSeparatePathsOnTheSameCredentialAccount() async throws {
        let (repairID, session) = fixture([.init(200, #"{"data":[{"id":"repair-model"}]}"#)])
        let (selectionID, _) = fixture([.init(200, #"{"data":[{"id":"selection-model"}]}"#)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials(), session: session)
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"), modelCatalogs: store)
        settings.configuration.textRepair.mode = .cloud
        settings.configuration.textRepair.provider = .custom
        settings.configuration.textRepair.baseURL = "http://localhost/\(repairID)/v1"
        settings.configuration.selectionEdit.mode = .cloud
        settings.configuration.selectionEdit.provider = .custom
        settings.configuration.selectionEdit.baseURL = "http://localhost/\(selectionID)/v1"
        let repair = settings.configuration.textRepair.endpoint
        let selection = settings.configuration.selectionEdit.cloudConfiguration.endpoint
        XCTAssertEqual(repair?.account, selection?.account)
        store.load(settings)
        store.load(settings, purpose: .selectionEdit)
        try await settle(store)
        try await settle(store, purpose: .selectionEdit)
        XCTAssertEqual(store.models(for: repair)?.map(\.id), ["repair-model"])
        XCTAssertEqual(store.models(for: selection)?.map(\.id), ["selection-model"])
        settings.configuration.textRepair.mode = .off
        XCTAssertEqual(store.state(for: .repair).status, .idle)
        XCTAssertEqual(store.state(for: .selectionEdit).status, .loaded)
    }

    @MainActor func testCustomWithoutCredentialUsesChatCompletionsAndAllowsManualIDAfter404() async throws {
        let (id, session) = fixture([.init(404), .init(400, #"{"error":{"param":"max_tokens"}}"#),
                                    .init(200, #"{"choices":[{"finish_reason":"stop","message":{"content":"The weather is pleasant today."}}]}"#)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials(), session: session)
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"), modelCatalogs: store)
        settings.configuration.textRepair.mode = .cloud
        settings.configuration.textRepair.provider = .custom
        settings.configuration.textRepair.baseURL = "http://localhost/" + id + "/v1/chat/completions/"
        store.load(settings)
        // Supersede a queued load before it can send, then run the replacement.
        store.load(settings, force: true)
        try await settle(store)
        XCTAssertEqual(store.state(for: .repair).status, .unlisted)
        let endpoint = try XCTUnwrap(settings.configuration.textRepair.endpoint)
        let client = CloudRepairClient(endpoint: endpoint, modelID: "manual-id", secrets: store.secrets, session: session, maySend: { true })
        try await client.testConnection()
        let requests = RepairHTTPFixture.exchanges.withLock { $0[id]!.requests }
        XCTAssertEqual(requests.map { $0.url!.lastPathComponent }, ["models", "completions", "completions"])
        XCTAssertEqual(requests.last?.url?.path, "/" + id + "/v1/chat/completions")
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(requests.last?.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["model", "messages"])
        XCTAssertEqual(body["model"] as? String, "manual-id")
    }
}
