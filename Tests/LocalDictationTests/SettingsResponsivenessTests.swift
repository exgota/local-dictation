import AppKit
import Synchronization
import SwiftUI
import XCTest
@testable import LocalDictation

/// The work Settings does on the main thread when it opens or switches tabs stays cached between uses.
final class SettingsResponsivenessTests: XCTestCase {
    /// A key store that counts its reads and can fail them.
    private final class CountingKeyStore: RepairSecretStoring {
        let keys: Mutex<[String: String]>
        let reads = Mutex<[String: Int]>([:])
        let fails = Mutex(false)
        init(_ keys: [RepairCredentialAccount: String]) { self.keys = Mutex(Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) })) }
        func key(for account: RepairCredentialAccount) throws -> String? {
            reads.withLock { $0[account.rawValue, default: 0] += 1 }
            if fails.withLock({ $0 }) { throw KeychainError(status: errSecInteractionNotAllowed) }
            return keys.withLock { $0[account.rawValue] }
        }
        func save(_ key: String, for account: RepairCredentialAccount) throws { keys.withLock { $0[account.rawValue] = key } }
        func remove(for account: RepairCredentialAccount) throws { keys.withLock { $0[account.rawValue] = nil } }
        func readCount(_ account: RepairCredentialAccount) -> Int { reads.withLock { $0[account.rawValue] ?? 0 } }
    }

    @MainActor private func makeStore(_ keys: CountingKeyStore) throws -> (CloudModelCatalogStore, DictationSettings, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        // A fresh catalog for every built-in provider, so no refresh sends a request.
        var cache: [String: CloudModelCatalogStore.Cached] = [:]
        for provider in [CloudRepairProvider.anthropic, .openai, .openrouter] {
            let endpoint = try XCTUnwrap(provider.endpoint())
            cache[endpoint.account.rawValue] = .init(models: [.init(id: "model", title: "Model")], loadedAt: Date(), baseURL: endpoint.baseURL)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let catalogURL = directory.appendingPathComponent("catalog.json")
        try JSONEncoder().encode(cache).write(to: catalogURL)
        let store = CloudModelCatalogStore(fileURL: catalogURL, secrets: keys)
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"), modelCatalogs: store)
        return (store, settings, directory)
    }

    @MainActor func testCredentialLocationsAreReadOnceUntilAKeyChanges() throws {
        let keys = CountingKeyStore([.anthropic: "key"])
        let (store, settings, directory) = try makeStore(keys)
        defer { try? FileManager.default.removeItem(at: directory) }
        let anthropic = try XCTUnwrap(CloudRepairProvider.anthropic.endpoint())
        let openAI = try XCTUnwrap(CloudRepairProvider.openai.endpoint())
        for _ in 0..<5 { store.refresh(settings) }
        XCTAssertEqual(keys.readCount(.anthropic), 1)
        XCTAssertEqual(keys.readCount(openAI.account), 1)
        XCTAssertEqual(store.state(for: anthropic).location, .keychain)
        XCTAssertEqual(store.state(for: openAI).status, .needsKey)

        try keys.save("new", for: openAI.account)
        store.credentialChanged(for: openAI.account, in: settings)
        XCTAssertEqual(keys.readCount(openAI.account), 2)
        XCTAssertEqual(store.state(for: openAI).location, .keychain)
        store.refresh(settings)
        XCTAssertEqual(keys.readCount(openAI.account), 2)

        try keys.remove(for: anthropic.account)
        store.credentialChanged(for: anthropic.account, in: settings, removed: true)
        store.refresh(settings)
        XCTAssertEqual(store.state(for: anthropic).status, .needsKey)
        XCTAssertNil(store.state(for: anthropic).location)
    }

    @MainActor func testUnreadableKeyIsReadAgainAndDiscardingRereadsEveryAccount() throws {
        let keys = CountingKeyStore([.anthropic: "key"])
        let (store, settings, directory) = try makeStore(keys)
        defer { try? FileManager.default.removeItem(at: directory) }
        let anthropic = try XCTUnwrap(CloudRepairProvider.anthropic.endpoint())
        keys.fails.withLock { $0 = true }
        store.refresh(settings)
        store.refresh(settings)
        XCTAssertEqual(store.state(for: anthropic).status, .unreadableKey)
        XCTAssertEqual(keys.readCount(.anthropic), 2)
        keys.fails.withLock { $0 = false }
        store.refresh(settings)
        XCTAssertEqual(store.state(for: anthropic).location, .keychain)
        XCTAssertEqual(keys.readCount(.anthropic), 3)
        store.discardCredentialLocations()
        store.refresh(settings)
        XCTAssertEqual(keys.readCount(.anthropic), 4)
    }

    @MainActor func testRepeatedRefreshPublishesNothingNew() throws {
        let keys = CountingKeyStore([.anthropic: "key"])
        let (store, settings, directory) = try makeStore(keys)
        defer { try? FileManager.default.removeItem(at: directory) }
        store.refresh(settings)
        var changes = 0
        let observation = store.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        for _ in 0..<3 { store.refresh(settings) }
        XCTAssertEqual(changes, 0)
    }

    func testApplicationDirectoryLooksUpEachApplicationOnceAndKeepsAPickedOne() throws {
        let directory = ApplicationDirectory()
        let first = directory.application(for: "com.apple.TextEdit")
        let url = try XCTUnwrap(first.url)
        XCTAssertEqual(first.name, "TextEdit")
        XCTAssertEqual(directory.application(for: "COM.APPLE.TEXTEDIT").url, url)
        XCTAssertNil(directory.application(for: "invalid.local-dictation.absent").url)
        directory.register(url, for: "invalid.local-dictation.absent")
        XCTAssertEqual(directory.application(for: "invalid.local-dictation.absent").name, "TextEdit")
    }

    func testApplicationIconIsRenderedOnceAtRowSize() throws {
        let directory = ApplicationDirectory()
        let url = try XCTUnwrap(directory.application(for: "com.apple.TextEdit").url)
        let icon = directory.icon(for: url)
        XCTAssertTrue(icon === directory.icon(for: url))
        XCTAssertEqual(icon.size, NSSize(width: SettingsListMetrics.iconSize, height: SettingsListMetrics.iconSize))
        XCTAssertEqual(icon.representations.map(\.pixelsWide).sorted(), [20, 40])
    }

    func testPreparedApplicationsAreReadyWithoutTheMainThread() throws {
        let directory = ApplicationDirectory()
        directory.prepare(["com.apple.TextEdit"])
        let deadline = Date().addingTimeInterval(5)
        var url: URL?
        while url == nil && Date() < deadline {
            url = directory.application(for: "com.apple.TextEdit").url
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertNotNil(url)
    }

    @MainActor func testTabSwitchResizeIsShort() {
        XCTAssertLessThanOrEqual(SettingsTabViewController.tabSwitchResizeDuration, 0.2)
        XCTAssertTrue(AudioInputDeviceCatalog.shared === AudioInputDeviceCatalog.shared)
    }

    @MainActor func testGeneralPaneOffersOpenAtLogin() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"),
                                         modelCatalogs: CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials()))
        let tabs = SettingsTabViewController(presentation: SettingsPresentation(settings: settings, availability: .available), initialPane: .general)
        let window = SettingsWindowController.makeWindow(tabs)
        defer { window.close() }
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        // General's switches are Open at login, F18 and Stop and send. The first two sit above the shortcut fields.
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(tabs.view)
        let switches = views.compactMap { $0 as? NSSwitch }.map { $0.convert($0.bounds, to: tabs.view) }
        let shortcutFields = views.filter { String(describing: type(of: $0)).contains("SettingsShortcutBezel") }
            .map { $0.convert($0.bounds, to: tabs.view) }
        XCTAssertEqual(switches.count, 3)
        let firstShortcut = try XCTUnwrap(shortcutFields.map(\.minY).min())
        XCTAssertEqual(switches.filter { $0.minY < firstShortcut }.count, 2, "Open at login joins F18 above the shortcuts")
    }

}
