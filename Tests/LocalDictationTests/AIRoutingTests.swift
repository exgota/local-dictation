import Foundation
import Synchronization
import XCTest
@testable import LocalDictation

final class AIRoutingTests: XCTestCase {
    private let anthropic = CloudRepairProvider.anthropic.endpoint()!
    private let openAI = CloudRepairProvider.openai.endpoint()!
    private let openRouter = CloudRepairProvider.openrouter.endpoint()!
    private let local = CloudRepairProvider.custom.endpoint(customURL: "http://localhost:11434/v1")!

    /// A key store holding the given accounts, recording what it is asked to change.
    private final class KeyStore: RepairSecretStoring {
        let keys: Mutex<[String: String]>
        init(_ keys: [RepairCredentialAccount: String]) { self.keys = Mutex(Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) })) }
        func key(for account: RepairCredentialAccount) throws -> String? { keys.withLock { $0[account.rawValue] } }
        func save(_ key: String, for account: RepairCredentialAccount) throws { keys.withLock { $0[account.rawValue] = key } }
        func remove(for account: RepairCredentialAccount) throws { keys.withLock { $0[account.rawValue] = nil } }
    }

    private func temporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("settings.json")
    }

    // MARK: settings.json

    func testVersion12SettingsDecodeUnchangedAndWriteTheSameTaskFields() throws {
        let original: [String: Any] = [
            "textRepair": ["mode": "cloud", "provider": "custom", "baseURL": "http://localhost:11434/v1", "modelID": "qwen3:8b",
                           "offlineFallback": false, "excludedApplications": ["com.apple.MobileSMS"], "customTerms": ["Supabase"]],
            "selectionEdit": ["mode": "cloud", "provider": "anthropic", "modelID": "claude-sonnet-5-5", "baseURL": "",
                              "offlineFallback": true],
        ]
        let configuration = try JSONDecoder().decode(DictationConfiguration.self, from: JSONSerialization.data(withJSONObject: original))
        XCTAssertTrue(configuration.invalidKeys.isEmpty)
        XCTAssertEqual(configuration.customServers, [])
        XCTAssertEqual(configuration.route(for: .repair), .model(local, "qwen3:8b"))
        XCTAssertEqual(configuration.route(for: .selectionEdit), .model(anthropic, "claude-sonnet-5-5"))

        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        XCTAssertEqual(written["customServers"] as? [String], [])
        for key in ["textRepair", "selectionEdit"] {
            let before = try XCTUnwrap(original[key] as? NSDictionary), after = try XCTUnwrap(written[key] as? NSDictionary)
            for (field, value) in before { XCTAssertEqual(after[field] as? NSObject, value as? NSObject, "\(key).\(field)") }
        }
        let reread = try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(reread, configuration)
    }

    func testAMalformedServerListFallsBackWithoutTouchingPrivacySettings() throws {
        let data = Data(#"{"customServers": "http://localhost", "textRepair": {"mode": "cloud", "provider": "anthropic"}}"#.utf8)
        let configuration = try JSONDecoder().decode(DictationConfiguration.self, from: data)
        XCTAssertEqual(configuration.customServers, [])
        XCTAssertEqual(configuration.invalidKeys, ["customServers"])
        XCTAssertFalse(configuration.modelProcessingRestricted)
        XCTAssertEqual(configuration.route(for: .repair), .model(anthropic, ""))
    }

    func testACustomServerInUseStaysListedAfterItsTaskMovesAway() {
        var configuration = DictationConfiguration()
        configuration.textRepair.mode = .cloud
        configuration.textRepair.provider = .custom
        configuration.textRepair.baseURL = "http://LOCALHOST:11434/v1/chat/completions"
        XCTAssertEqual(configuration.customServerEndpoints, [local])
        XCTAssertEqual(configuration.customServers, [], "Opening settings writes nothing")
        configuration.setRoute(.appleIntelligence, for: .repair)
        XCTAssertEqual(configuration.customServers, ["http://localhost:11434/v1"])
        XCTAssertEqual(configuration.customServerEndpoints, [local])
        configuration.setRoute(.model(local, ""), for: .selectionEdit)
        XCTAssertEqual(configuration.customServers.count, 1, "The same server is listed once")
        XCTAssertEqual(configuration.selectionEdit.mode, .cloud)
        XCTAssertEqual(configuration.selectionEdit.baseURL, "http://localhost:11434/v1")
    }

    func testRoutesWriteTheExistingFieldsAndFollowRepair() {
        var configuration = DictationConfiguration()
        XCTAssertEqual(configuration.route(for: .repair), .appleIntelligence)
        XCTAssertEqual(configuration.route(for: .selectionEdit), .followRepair)
        configuration.setRoute(.model(openRouter, "sample/second"), for: .repair)
        XCTAssertEqual(configuration.textRepair.mode, .cloud)
        XCTAssertEqual(configuration.textRepair.provider, .openrouter)
        XCTAssertEqual(configuration.textRepair.modelID, "sample/second")
        XCTAssertEqual(configuration.destination(for: .selectionEdit), openRouter, "Same as Repair sends to Repair's provider")
        configuration.setRoute(.appleIntelligence, for: .selectionEdit)
        XCTAssertEqual(configuration.selectionEdit.mode, .appleIntelligence)
        XCTAssertNil(configuration.destination(for: .selectionEdit))
        configuration.setRoute(.off, for: .selectionEdit)
        XCTAssertEqual(configuration.selectionEdit.mode, .followRepair, "Edit selection has no Off; it follows Repair")
        configuration.textRepair.provider = .custom
        configuration.textRepair.baseURL = "not a url"
        XCTAssertEqual(configuration.route(for: .repair), .invalidServer)
        XCTAssertNil(configuration.destination(for: .repair))
    }

    // MARK: Provider keys

    @MainActor func testFirstRunListsNothingAndSavedKeysAppearWithoutReentry() throws {
        let file = try temporaryFile()
        let empty = CloudModelCatalogStore(fileURL: nil, secrets: KeyStore([:]))
        let settings = DictationSettings(fileURL: file, modelCatalogs: empty)
        empty.refresh(settings)
        XCTAssertEqual(AIProviderEntry.entries(configuration: settings.configuration) { empty.state(for: $0) }, [])

        // Keys saved by an earlier version, in Keychain or the device store, show as saved on the first read.
        let saved = CloudModelCatalogStore(fileURL: nil, secrets: KeyStore([.anthropic: "a", .openrouter: "b"]))
        let catalogURL = file.deletingLastPathComponent().appendingPathComponent("catalog.json")
        let fresh = [anthropic, openRouter].reduce(into: [String: CloudModelCatalogStore.Cached]()) {
            $0[$1.account.rawValue] = .init(models: [.init(id: "m", title: "M")], loadedAt: Date(), baseURL: $1.baseURL)
        }
        try JSONEncoder().encode(fresh).write(to: catalogURL)
        let cached = CloudModelCatalogStore(fileURL: catalogURL, secrets: saved.secrets)
        let configured = DictationSettings(fileURL: file, modelCatalogs: cached)
        cached.refresh(configured)
        let entries = AIProviderEntry.entries(configuration: configured.configuration) { cached.state(for: $0) }
        XCTAssertEqual(entries.map(\.endpoint), [anthropic, openRouter])
        XCTAssertEqual(entries.map(\.key), [.saved(.keychain), .saved(.keychain)])
        XCTAssertEqual(entries.map(\.usageLabel), ["Not in use", "Not in use"])

        configured.configuration.setRoute(.model(anthropic, ""), for: .repair)
        configured.configuration.setRoute(.model(openAI, ""), for: .selectionEdit)
        let routed = AIProviderEntry.entries(configuration: configured.configuration) { cached.state(for: $0) }
        XCTAssertEqual(routed.map(\.endpoint), [anthropic, openAI, openRouter], "A provider a task uses is listed even without a key")
        XCTAssertEqual(routed.map(\.usageLabel), ["Repair", "Edit selection", "Not in use"])
        XCTAssertEqual(routed[1].key, .missing)
        configured.configuration.setRoute(.followRepair, for: .selectionEdit)
        XCTAssertEqual(AIProviderEntry.entries(configuration: configured.configuration) { cached.state(for: $0) }.first?.usageLabel,
                       "Repair & Edit selection")
    }

    func testRemovingAProviderMovesEveryTaskThatUsedIt() {
        var configuration = DictationConfiguration()
        configuration.setRoute(.model(anthropic, ""), for: .repair)
        configuration.setRoute(.model(anthropic, "claude-sonnet-5-5"), for: .selectionEdit)
        XCTAssertEqual(configuration.removeProvider(anthropic, availability: .available), [.repair, .selectionEdit])
        XCTAssertEqual(configuration.route(for: .repair), .appleIntelligence)
        XCTAssertEqual(configuration.route(for: .selectionEdit), .appleIntelligence)
        XCTAssertNil(configuration.destination(for: .repair))

        // Where Apple Intelligence can't run, Repair turns off and Edit selection follows it.
        configuration.setRoute(.model(openAI, ""), for: .repair)
        configuration.setRoute(.model(local, ""), for: .selectionEdit)
        XCTAssertEqual(configuration.removeProvider(openAI, availability: .unsupported), [.repair])
        XCTAssertEqual(configuration.route(for: .repair), .off)
        XCTAssertEqual(configuration.route(for: .selectionEdit), .model(local, ""), "Other routes are untouched")
        XCTAssertEqual(configuration.removeProvider(local, availability: .disabledInSystemSettings), [.selectionEdit])
        XCTAssertEqual(configuration.route(for: .selectionEdit), .followRepair)
        XCTAssertEqual(configuration.customServers, [])
        XCTAssertNil(configuration.destination(for: .selectionEdit))
    }

    func testCustomServersOnOneOriginShareTheirKeyUntilTheLastIsRemoved() {
        var configuration = DictationConfiguration()
        configuration.addCustomServer("http://localhost:11434/v1")
        configuration.addCustomServer("http://localhost:11434/other/v1")
        configuration.removeProvider(local, availability: .available)
        XCTAssertTrue(configuration.usesCredential(local.account))
        configuration.removeProvider(CloudRepairProvider.custom.endpoint(customURL: "http://localhost:11434/other/v1")!, availability: .available)
        XCTAssertFalse(configuration.usesCredential(local.account))
        XCTAssertFalse(configuration.addCustomServer("http://example.com/v1"), "Plain HTTP is refused unless the server runs on this Mac")
    }

    func testReplacingAServerURLMovesTheTasksThatUseIt() {
        var configuration = DictationConfiguration()
        configuration.setRoute(.model(local, "qwen3:8b"), for: .repair)
        XCTAssertFalse(configuration.replaceCustomServer(local, with: "http://studio.local:8080/v1"),
                       "Plain HTTP to another machine is refused")
        XCTAssertTrue(configuration.replaceCustomServer(local, with: "https://studio.local:8080/v1"))
        let moved = CloudRepairProvider.custom.endpoint(customURL: "https://studio.local:8080/v1")!
        XCTAssertEqual(configuration.route(for: .repair), .model(moved, ""))
        XCTAssertEqual(configuration.customServers, ["https://studio.local:8080/v1"])
    }

    func testPrivacySummaryNamesWhatLeavesThisMac() {
        var configuration = DictationConfiguration()
        XCTAssertEqual(configuration.privacySummary, "Everything stays on this Mac.")
        configuration.setRoute(.model(anthropic, ""), for: .repair)
        XCTAssertEqual(configuration.privacySummary, "Audio stays on this Mac. Dictated and selected text go to Anthropic.")
        configuration.setRoute(.appleIntelligence, for: .selectionEdit)
        XCTAssertEqual(configuration.privacySummary, "Audio stays on this Mac. Dictated text goes to Anthropic.")
        configuration.setRoute(.model(local, ""), for: .selectionEdit)
        XCTAssertEqual(configuration.privacySummary, "Audio stays on this Mac. Dictated text goes to Anthropic, selected text to localhost:11434.")
        configuration.setRoute(.off, for: .repair)
        XCTAssertEqual(configuration.privacySummary, "Audio stays on this Mac. Selected text goes to localhost:11434.")
        configuration.modelProcessingRestricted = true
        XCTAssertTrue(configuration.privacySummary.contains("paused"))
    }

    // MARK: Model catalogs

    func testModelMenusShowShortCatalogsWholeAndGroupLongOnes() {
        let claude = ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"].map { CloudModel(id: $0, title: $0) }
        let short = AIModelMenu.make(for: anthropic, catalog: claude, selected: nil)
        XCTAssertEqual(short.recommended?.id, "claude-haiku-5-5")
        XCTAssertEqual(short.inline.map(\.id), ["claude-sonnet-5-5", "claude-opus-5-5"])
        XCTAssertEqual(short.more, [])

        let gpt = (0..<20).map { CloudModel(id: "gpt-\($0)", title: "GPT \($0)") } + [.init(id: "gpt-6-luna", title: "GPT-6 Luna")]
        let long = AIModelMenu.make(for: openAI, catalog: gpt, selected: "gpt-15")
        XCTAssertEqual(long.recommended?.id, "gpt-6-luna")
        XCTAssertEqual(long.inline.map(\.id), ["gpt-15", "gpt-0"], "The current choice stays in view within the top three")
        XCTAssertEqual(long.more.count, 1)
        XCTAssertEqual(long.more[0].models.count, 21 - 3)
        XCTAssertFalse(long.more[0].models.contains { $0.id == "gpt-15" || $0.id == "gpt-6-luna" })
        let unselected = AIModelMenu.make(for: openAI, catalog: gpt, selected: nil)
        XCTAssertEqual(unselected.inline.map(\.id), ["gpt-0", "gpt-1"], "Three models in all at the top level")
        XCTAssertEqual(unselected.more.first?.models.count, 21 - 3)
        let recommendedSelected = AIModelMenu.make(for: openAI, catalog: gpt, selected: "gpt-6-luna")
        XCTAssertEqual(recommendedSelected.inline.map(\.id), ["gpt-0", "gpt-1"])

        // Four models show whole; a fifth puts all but the top three under More Models.
        let four = claude + [CloudModel(id: "claude-fable-5-2", title: "Claude Fable 5.2")]
        XCTAssertEqual(AIModelMenu.make(for: anthropic, catalog: four, selected: nil).inline.count, 3)
        XCTAssertEqual(AIModelMenu.make(for: anthropic, catalog: four, selected: nil).more, [])
        let five = four + [CloudModel(id: "claude-fable-5-1", title: "Claude Fable 5.1")]
        let fiveMenu = AIModelMenu.make(for: anthropic, catalog: five, selected: "claude-fable-5-1")
        XCTAssertEqual(fiveMenu.recommended?.id, "claude-haiku-5-5")
        XCTAssertEqual(fiveMenu.inline.map(\.id), ["claude-fable-5-1", "claude-sonnet-5-5"], "An older current model stays checked in view")
        XCTAssertEqual(fiveMenu.more.first?.models.map(\.id), ["claude-opus-5-5", "claude-fable-5-2"])

        let router = [CloudModel(id: "openai/gpt-6-luna", title: "GPT-6 Luna", vendor: "OpenAI"),
                      .init(id: "z/b", title: "B", vendor: "Zeta"), .init(id: "a/c", title: "C", vendor: "alpha"),
                      .init(id: "z/d", title: "D", vendor: "Zeta")]
        let grouped = AIModelMenu.make(for: openRouter, catalog: router, selected: nil)
        XCTAssertEqual(grouped.recommended?.id, "openai/gpt-6-luna")
        XCTAssertEqual(grouped.inline, [])
        XCTAssertEqual(grouped.more.map(\.title), ["alpha", "Zeta"])
        XCTAssertEqual(grouped.more.last?.models.map(\.id), ["z/b", "z/d"])

        let unlisted = AIModelMenu.make(for: local, catalog: nil, selected: "manual-id")
        XCTAssertNil(unlisted.recommended)
        XCTAssertEqual(unlisted.inline.map(\.id), ["manual-id"])
    }

    @MainActor func testCatalogsLoadPerProviderAndServeBothTasks() async throws {
        let id = UUID().uuidString
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RepairHTTPFixture.self]
        let session = URLSession(configuration: configuration)
        RepairHTTPFixture.exchanges.withLock {
            $0[id] = .init(replies: [.init(200, #"{"data":[{"id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5"}],"has_more":false}"#)])
        }
        defer { session.invalidateAndCancel(); RepairHTTPFixture.exchanges.withLock { $0[id] = nil } }
        let store = CloudModelCatalogStore(fileURL: nil, secrets: KeyStore([.anthropic: id]), session: session)
        let settings = DictationSettings(fileURL: try temporaryFile(), modelCatalogs: store)
        // Neither task uses Anthropic yet; its saved key still lists its models for both menus.
        store.refresh(settings)
        let deadline = ContinuousClock.now + .seconds(2)
        while store.state(for: anthropic).status == .loading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.state(for: anthropic).status, .loaded)
        XCTAssertEqual(store.state(for: openAI).status, .needsKey, "A provider without a key is never contacted")
        XCTAssertEqual(store.models(for: anthropic)?.map(\.title), ["Claude Haiku 5.5"])
        XCTAssertEqual(RepairHTTPFixture.exchanges.withLock { $0[id]!.requests.count }, 1)

        settings.configuration.setRoute(.model(anthropic, ""), for: .repair)
        settings.configuration.setRoute(.model(anthropic, "claude-haiku-5-5"), for: .selectionEdit)
        for purpose in TextModelPurpose.allCases { store.load(settings, purpose: purpose) }
        XCTAssertEqual(store.state(for: .repair).status, .loaded)
        XCTAssertEqual(store.state(for: .selectionEdit).status, .loaded)
        XCTAssertEqual(RepairHTTPFixture.exchanges.withLock { $0[id]!.requests.count }, 1, "One catalog serves both tasks")
        let contents = AIPane.menuContents(.selectionEdit, configuration: settings.configuration,
            entries: AIProviderEntry.entries(configuration: settings.configuration) { store.state(for: $0) },
            catalogs: store, availability: .available)
        XCTAssertEqual(contents.selectedModel, "claude-haiku-5-5")
        XCTAssertEqual(contents.sections.map(\.endpoint), [anthropic])
        XCTAssertEqual(contents.sections.first?.menu.recommended?.title, "Claude Haiku 5.5")

        // A rejection reported by either task marks the provider's key.
        store.record(.http(401), for: settings.configuration.textRepair, in: settings, test: true)
        XCTAssertEqual(store.state(for: anthropic).problem, .rejectedKey)
        XCTAssertEqual(AIProviderEntry.entries(configuration: settings.configuration) { store.state(for: $0) }.first?.key, .rejected)
        store.record(nil, for: settings.configuration.textRepair, in: settings)
        XCTAssertNil(store.state(for: anthropic).problem)
    }

    @MainActor func testRouteMenuListsEachProviderUnderItsNameAndKeepsLongCatalogsInSubmenus() throws {
        // The menu sends its action through the application object, which no earlier test is certain to have created.
        _ = NSApplication.shared
        let claude = [CloudModel(id: "claude-haiku-5-5", title: "Claude Haiku 5.5"), .init(id: "claude-sonnet-5-5", title: "Claude Sonnet 5.5")]
        let router = [CloudModel(id: "openai/gpt-6-luna", title: "GPT-6 Luna", vendor: "OpenAI"),
                      .init(id: "sample/second", title: "Second model", vendor: "Sample")]
        let contents = AIRoutePopUpButton.Contents(purpose: .selectionEdit, route: .model(openRouter, "sample/second"),
            selectedModel: "sample/second", availability: .available, sections: [
                .init(endpoint: anthropic, menu: .make(for: anthropic, catalog: claude, selected: nil), note: nil, acceptsModelIdentifier: false),
                .init(endpoint: openRouter, menu: .make(for: openRouter, catalog: router, selected: "sample/second"), note: nil,
                      acceptsModelIdentifier: false),
                .init(endpoint: local, menu: .make(for: local, catalog: nil, selected: nil), note: "This server doesn’t list models",
                      acceptsModelIdentifier: true),
            ])
        var chosen: AIRoute?
        let button = AIRoutePopUpButton(contents: contents, choose: { chosen = $0 }, addProvider: {}, enterModelIdentifier: { _ in })
        let coordinator = button.makeCoordinator()
        coordinator.contents = contents
        let menu = coordinator.makeMenu()
        let titles = menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
        XCTAssertEqual(titles, ["Same as Repair", "Apple Intelligence", "—", "Anthropic", "Claude Haiku 5.5", "Claude Sonnet 5.5",
                                "—", "OpenRouter", "GPT-6 Luna", "Second model", "—", "localhost:11434",
                                "This server doesn’t list models", "Other Model…", "—", "Add Provider…"])
        XCTAssertTrue(menu.items[3].isSectionHeader)
        XCTAssertEqual(menu.items[4].subtitle, "Recommended")
        XCTAssertTrue(menu.items[4].image?.isTemplate == true, "Model items carry the provider's mark as a template image")
        XCTAssertFalse(menu.items[12].isEnabled)

        let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
        popUp.menu = menu
        coordinator.showSelection(in: popUp)
        XCTAssertEqual(popUp.titleOfSelectedItem, "Second model", "The chosen model is shown, not the recommendation")
        menu.performActionForItem(at: try XCTUnwrap(titles.firstIndex(of: "Claude Sonnet 5.5")))
        XCTAssertEqual(chosen, .model(anthropic, "claude-sonnet-5-5"))
        menu.performActionForItem(at: try XCTUnwrap(titles.firstIndex(of: "Claude Haiku 5.5")))
        XCTAssertEqual(chosen, .model(anthropic, ""), "The recommended item follows the recommendation")

        // A model chosen from a vendor submenu shows through a hidden item.
        let many = (0..<12).map { CloudModel(id: "v\($0 % 3)/m\($0)", title: "Model \($0)", vendor: "Vendor \($0 % 3)") }
        let grouped = AIRoutePopUpButton.Contents(purpose: .repair, route: .model(openRouter, "v1/m7"), selectedModel: "v1/m7",
            availability: .unsupported, sections: [.init(endpoint: openRouter, menu: .make(for: openRouter, catalog: many, selected: nil),
                                                         note: nil, acceptsModelIdentifier: false)])
        coordinator.contents = grouped
        popUp.menu = coordinator.makeMenu()
        coordinator.showSelection(in: popUp)
        XCTAssertEqual(popUp.titleOfSelectedItem, "Model 7")
        XCTAssertFalse(popUp.menu!.items.contains { $0.title == "Apple Intelligence" }, "Unsupported Macs omit Apple Intelligence")
        for availability in [AppleIntelligenceAvailability.unsupported, .disabledInSystemSettings] {
            let repair = AIRoutePopUpButton.Contents(purpose: .repair, route: .off, selectedModel: nil,
                                                    availability: availability, sections: [])
            coordinator.contents = repair
            let menu = coordinator.makeMenu()
            let cleanup = try XCTUnwrap(menu.items.firstIndex { $0.title == "On-device cleanup" })
            XCTAssertTrue(menu.items[cleanup].isEnabled)
            menu.performActionForItem(at: cleanup)
            XCTAssertEqual(chosen, .appleIntelligence)
        }
        let more = try XCTUnwrap(popUp.menu!.items.first { $0.title == "More Models" }?.submenu)
        XCTAssertEqual(more.items.map { $0.isSeparatorItem ? "—" : $0.title }, ["Vendor 0", "Vendor 1", "Vendor 2", "—", "Other Model…"])
    }

    // MARK: Marks

    func testProviderMarksParseToTheirPublishedProportions() {
        for (provider, width, height) in [(CloudRepairProvider.anthropic, 34.288, 24.0), (.openai, 348.48, 348.48), (.openrouter, 365.556, 258.298)] {
            let bounds = ProviderMark.path(for: provider)!.boundingBoxOfPath
            XCTAssertEqual(bounds.width, width, accuracy: width * 0.02, provider.rawValue)
            XCTAssertEqual(bounds.height, height, accuracy: height * 0.02, provider.rawValue)
        }
        XCTAssertNil(ProviderMark.path(for: .custom))
        let square = CGRect(x: 0, y: 0, width: 20, height: 20)
        for provider in [CloudRepairProvider.anthropic, .openai, .openrouter] {
            let fitted = ProviderMark.fitted(ProviderMark.path(for: provider)!, in: square, scale: ProviderMark.scale(for: provider)).boundingBoxOfPath
            XCTAssertTrue(square.insetBy(dx: 2, dy: 2).contains(fitted), provider.rawValue)
            XCTAssertEqual(fitted.midX, 10, accuracy: 0.01)
            XCTAssertEqual(fitted.midY, 10, accuracy: 0.01)
        }
    }

    func testSVGPathDataReadsRelativeSmoothAndExponentForms() {
        let path = SVGPathData.path("M1-1.5e-1l2,0s1 1 2 2q1 1 2 0t2 0h1v1z")
        let bounds = path.boundingBoxOfPath
        XCTAssertEqual(bounds.minX, 1, accuracy: 0.001)
        XCTAssertEqual(bounds.minY, -0.15, accuracy: 0.001)
        XCTAssertEqual(bounds.maxX, 10, accuracy: 0.001)
    }
}
