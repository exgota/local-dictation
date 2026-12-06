import AppKit
import SwiftUI
import XCTest
@testable import LocalDictation

@MainActor final class SettingsAttentionTests: XCTestCase {
    private var config = DictationConfiguration()
    private var notices = SettingsNotices()
    private var availability = AppleIntelligenceAvailability.available
    private var status = CloudModelCatalogStore.Status.idle
    private var problem: CloudModelCatalogStore.Problem?
    private var hasKey = true
    private var modelID: String? = "sample"
    private var folderFailed = false
    private var update: String?
    private var items: [SettingsAttention] {
        SettingsAttention.items(configuration: config, notices: notices, availability: availability, status: status, problem: problem,
                                hasKey: hasKey, modelID: modelID, folderFailed: folderFailed, update: update)
    }

    func testBlockingNoticesSortBeforeActionsAndClearIndependently() {
        XCTAssertTrue(items.isEmpty)
        notices = .init(accessibilityOff: true, microphoneOff: true, model: .notInstalled, functionKeyConflict: true)
        folderFailed = true
        config.transcriptFolder.isEnabled = true
        update = "2"
        XCTAssertEqual(items.map(\.id), [.microphone, .speechModel, .accessibility, .functionKey, .folder, .update])
        notices.microphoneOff = false
        notices.model = .failed(.download, message: "irrelevant")
        XCTAssertEqual(items.first?.detail, "Download failed")
        notices.model = .failed(.load, message: "irrelevant")
        XCTAssertEqual(items.first?.detail, "Couldn’t load")
        notices.model = .installing(.downloading, fraction: 0.5)
        XCTAssertEqual(items.first?.id, .accessibility)
        notices.accessibilityOff = false
        config.trigger = .rightOption
        config.transcriptFolder.isEnabled = false
        XCTAssertEqual(items.map(\.id), [.update])
        update = nil
        XCTAssertTrue(items.isEmpty)
    }

    func testAppleIntelligenceBannerRequiresSelectedModeAndUserAction() {
        for mode in TextRepairMode.allCases {
            config.textRepair.mode = mode
            for state: AppleIntelligenceAvailability in [.available, .preparing, .unsupported, .disabledInSystemSettings] {
                availability = state
                XCTAssertEqual(items.map(\.id), mode == .appleIntelligence && state == .disabledInSystemSettings ? [.appleIntelligence] : [])
            }
        }
    }

    func testCloudBannerUsesFirstActionableFailureInDependencyOrder() {
        config.textRepair.mode = .cloud
        config.textRepair.provider = .custom
        hasKey = false
        status = .unreadableKey
        XCTAssertEqual(items.first?.detail, "Custom · needs base URL")
        config.textRepair.baseURL = "http://example.com"
        XCTAssertEqual(items.first?.detail, "Custom · check base URL")
        config.textRepair.baseURL = "http://localhost/v1"
        XCTAssertEqual(items.first?.detail, "Custom · can’t read key")
        status = .loaded
        XCTAssertTrue(items.isEmpty)
        config.textRepair.provider = .openai
        problem = .rejectedKey
        XCTAssertEqual(items.first?.detail, "OpenAI · needs key")
        hasKey = true
        XCTAssertEqual(items.first?.detail, "OpenAI · key rejected")
        problem = .missingModel
        modelID = nil
        XCTAssertEqual(items.first?.detail, "OpenAI · choose model")
        modelID = "chosen"
        XCTAssertEqual(items.first?.detail, "OpenAI · model not found")
        problem = nil
        modelID = nil
        status = .loading
        XCTAssertTrue(items.isEmpty)
        status = .failed
        modelID = "resolved"
        XCTAssertTrue(items.isEmpty)
        problem = .rejectedKey
        config.textRepair.mode = .off
        XCTAssertTrue(items.isEmpty)
    }

    func testRuntimeKeyRejectionRequiresConsecutiveFailuresAndSuccessOrSettingsClearIt() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials())
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"), modelCatalogs: store)
        settings.configuration.textRepair.mode = .cloud
        let repair = settings.configuration.textRepair
        for failure in [401, 503, 403] { store.record(.http(failure), for: repair, in: settings) }
        XCTAssertNil(store.state(for: .repair).problem)
        store.record(.http(401), for: repair, in: settings)
        XCTAssertEqual(store.state(for: .repair).problem, .rejectedKey)
        store.record(nil, for: repair, in: settings)
        XCTAssertNil(store.state(for: .repair).problem)
        store.record(.http(404), for: repair, in: settings, test: true)
        XCTAssertEqual(store.state(for: .repair).problem, .missingModel)
        settings.configuration.cueVolume = 0.9
        XCTAssertEqual(store.state(for: .repair).problem, .missingModel, "A change outside repair leaves the problem in place")
        settings.configuration.textRepair.modelID = "another"
        XCTAssertNil(store.state(for: .repair).problem)
        store.record(.http(404), for: settings.configuration.textRepair, in: settings, test: true)
        settings.configuration.textRepair.mode = .off
        XCTAssertNil(store.state(for: .repair).problem)
        store.record(.http(401), for: repair, in: settings, test: true)
        XCTAssertNil(store.state(for: .repair).problem)
    }

    func testProblemsMarkTheirTabsButAnUpdateDoesNot() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let settings = DictationSettings(fileURL: fileURL)
        settings.pendingUpdateVersion = "2"
        settings.configuration.textRepair.mode = .off
        let presentation = SettingsPresentation(settings: settings, availability: .disabledInSystemSettings)
        let tabs = SettingsTabViewController(presentation: presentation, initialPane: .text)
        let window = SettingsWindowController.makeWindow(tabs)
        defer { window.close() }
        window.layoutIfNeeded()
        // A marked tab shows its glyph with the caution triangle and names its problems in the help tag. The system
        // indicator badge is never used.
        func marked() -> [String] {
            tabs.updateAttentionMarks()
            let items = window.toolbar?.items ?? []
            XCTAssertTrue(items.allSatisfy { $0.badge == nil })
            return items.compactMap { item in
                guard let pane = SettingsPane(rawValue: item.itemIdentifier.rawValue) else { return nil }
                let warning = SettingsTabGlyph.image(for: pane, showsWarning: true)
                XCTAssertEqual(item.image === warning, item.toolTip != nil, item.label)
                return item.image === warning ? item.label : nil
            }
        }
        XCTAssertEqual(marked(), [])
        settings.configuration.textRepair.mode = .appleIntelligence
        presentation.notices = .init(microphoneOff: true)
        XCTAssertEqual(marked(), ["General", "Repair"])
        XCTAssertEqual(window.toolbar?.items.first?.toolTip, "Microphone access is off")
        XCTAssertEqual(window.toolbar?.items.first { $0.label == "Repair" }?.toolTip, "Apple Intelligence is off")
        settings.configuration.textRepair.mode = .off
        presentation.notices = .init()
        XCTAssertEqual(marked(), [])
        XCTAssertTrue((window.toolbar?.items ?? []).allSatisfy { $0.image === SettingsTabGlyph.image(for: SettingsPane(rawValue: $0.itemIdentifier.rawValue)!) })
    }

    func testDimmedAppleIntelligenceSegmentRetainsStoredSelectionAndRejectsActions() throws {
        var mode = TextRepairMode.appleIntelligence, writes = 0
        let binding = Binding(get: { mode }, set: { mode = $0; writes += 1 })
        let hosting = NSHostingController(rootView: Form {
            LabeledContent("Mode") { RepairModeControl(mode: binding, availability: .disabledInSystemSettings).fixedSize() }
        }.formStyle(.grouped))
        let window = SettingsWindowController.makeWindow(hosting)
        defer { window.close() }
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        func find(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl { return control }
            return view.subviews.compactMap(find).first
        }
        let control = try XCTUnwrap(find(hosting.view))
        XCTAssertFalse(control.isEnabled(forSegment: 1))
        XCTAssertEqual(control.selectedSegment, 1)
        _ = control.sendAction(control.action, to: control.target)
        XCTAssertEqual(mode, .appleIntelligence)
        XCTAssertEqual(writes, 0)
        control.selectedSegment = 0
        _ = control.sendAction(control.action, to: control.target)
        XCTAssertEqual(mode, .off)
        XCTAssertEqual(writes, 1)
    }
}
