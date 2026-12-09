import AppKit
import SwiftUI
import TextProcessing
import XCTest
@testable import LocalDictation

final class TextRepairSettingsTests: XCTestCase {
    private func settingsFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("settings.json")
    }

    func testOlderFilesDefaultToOnDeviceRepairAndCloudRequiresOptIn() throws {
        for data in [Data("{}".utf8), Data(#"{"textRepair":{}}"#.utf8)] {
            let settings = try JSONDecoder().decode(DictationConfiguration.self, from: data).textRepair
            XCTAssertEqual(settings.mode, .appleIntelligence)
            XCTAssertEqual(settings.provider, .openai)
        }
    }

    func testMalformedRepairSettingsFailClosed() throws {
        for block in [#"{"cloudEnabled":true,"provider":"unknown"}"#, #"{"cloudEnabled":true,"excludedApplications":42}"#,
                      #"{"cloudEnabled":true,"excludedApplications":null}"#, #"{"cloudEnabled":true,"provider":null}"#] {
            let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: Data("{\"textRepair\":\(block)}".utf8))
            XCTAssertEqual(decoded.textRepair.mode, .off)
            XCTAssertEqual(decoded.invalidKeys, ["textRepair"])
        }
        let data = Data(#"{"textRepair":{"cloudEnabled":true,"provider":"anthropic","model":"unknown"}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DictationConfiguration.self, from: data).textRepair.mode, .appleIntelligence)
    }

    func testUnreadablePrivacyFieldsInNewSchemaSuspendRepair() throws {
        for block in [#"{"mode":"cloud","provider":"openai","excludedApplications":null}"#,
                      #"{"mode":"cloud","provider":"openrouter","excludedApplications":[null]}"#,
                      #"{"mode":"cloud","provider":null}"#, #"{"mode":"cloud","offlineFallback":false}"#,
                      #"{"mode":"cloud","provider":"anthropic","offlineFallback":null}"#] {
            let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: Data("{\"textRepair\":\(block)}".utf8))
            XCTAssertEqual(decoded.textRepair.mode, .off)
            XCTAssertEqual(decoded.invalidKeys, ["textRepair"])
        }
    }

    @MainActor func testMalformedFileSuspendsRepairUntilValidPreferencesReturn() throws {
        let file = try settingsFile()
        let settings = DictationSettings(fileURL: file)
        settings.configuration.textRepair.mode = .cloud
        let valid = try Data(contentsOf: file)
        let incomplete = Data("{".utf8)
        try incomplete.write(to: file)
        XCTAssertEqual(DictationSettings.readConfiguration(fileURL: file).textRepair.mode, .off)
        settings.reload()
        XCTAssertEqual(settings.configuration.textRepair.mode, .off)
        XCTAssertEqual(try Data(contentsOf: file), incomplete)
        try valid.write(to: file)
        settings.reload()
        XCTAssertEqual(settings.configuration.textRepair.mode, .cloud)
        let unknownPolicy = Data(#"{"profiles":{"overrides":null},"textRepair":{"cloudEnabled":true}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DictationConfiguration.self, from: unknownPolicy).textRepair.mode, .off)
    }

    @MainActor func testRepairInstructionsIncludeSavedCorrectionsOnlyWhenEnabled() throws {
        let file = try settingsFile()
        let settings = DictationSettings(fileURL: file)
        let vocabulary = file.deletingLastPathComponent().appendingPathComponent("vocabulary.json")
        try VocabularyCorrections(corrections: [.init(canonical: "SampleConfig", mishearings: ["sample config"])]).save(to: vocabulary)
        settings.configuration.textRepair.customTerms = ["SampleProject"]
        let pipeline = TranscriptPipeline(settings: settings, vocabularyURL: vocabulary)
        for enabled in [false, true, false] {
            settings.configuration.vocabularyCorrectionsEnabled = enabled
            let request = pipeline.repairRequest(for: "Open the file.")
            XCTAssertEqual(request.glossary, enabled ? ["SampleConfig", "SampleProject"] : [])
            XCTAssertEqual(request.vocabulary.corrections.count, enabled ? 1 : 0)
        }
    }

    @MainActor func testLateFocusAndRecreatedElementsRequireBothOriginalConsentAndVerifiedCurrentFocus() {
        var configuration = DictationConfiguration()
        configuration.textRepair.mode = .cloud
        let target = InsertionTarget(processIdentifier: 1, applicationName: "Editor", bundleIdentifier: "example.editor", focusedElement: nil)
        let original = TranscriptRepairPermission.capture(for: target, configuration: configuration)
        XCTAssertEqual(original.cloud?.endpoint.provider, .openai)
        let captured = AXUIElementCreateApplication(-100)
        let replacement = AXUIElementCreateApplication(-101)
        let completed = InsertionTarget(processIdentifier: target.processIdentifier, applicationName: target.applicationName,
                                        bundleIdentifier: target.bundleIdentifier, focusedElement: captured)
        func verified(_ element: AXUIElement?, secure: Bool = false) -> TranscriptRepairPermission {
            .current(for: completed, configuration: configuration, resolve: { _ in element },
                     isUnprotected: { current in CFEqual(current, replacement) && !secure })
        }
        XCTAssertFalse(CFEqual(captured, replacement))
        XCTAssertEqual(original.intersection(with: verified(nil)), .init())
        XCTAssertEqual(original.intersection(with: verified(replacement)), original)
        XCTAssertEqual(original.intersection(with: verified(replacement, secure: true)), .init())
        configuration.textRepair.mode = .off
        let revoked = original.intersection(with: .consent(for: target, configuration: configuration))
        configuration.textRepair.mode = .cloud
        XCTAssertNil(revoked.intersection(with: verified(replacement)).cloud)
    }

    @MainActor func testRoundTripPersistsOnlyPreferencesForEitherProvider() throws {
        let file = try settingsFile()
        let settings = DictationSettings(fileURL: file)
        for provider in CloudRepairProvider.allCases {
            var repair = TextRepairConfiguration()
            repair.offlineFallback = false
            repair.mode = .cloud
            repair.baseURL = "http://localhost:8000/v1"
            repair.modelID = "selected"
            repair.provider = provider
            repair.excludedApplications = ["example.journal"]
            repair.customTerms = ["/inspect"]
            settings.configuration.textRepair = repair
            XCTAssertEqual(DictationSettings.readConfiguration(fileURL: file).textRepair, repair)
            let data = try Data(contentsOf: file)
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let encoded = try XCTUnwrap(document["textRepair"] as? [String: Any])
            XCTAssertEqual(Set(encoded.keys), ["mode", "offlineFallback", "provider", "baseURL", "modelID", "excludedApplications", "customTerms"])
            XCTAssertEqual(encoded["modelID"] as? String, "selected")
        }

        // Even a hand-added credential is never read by the app or encoded when preferences are next saved.
        let syntheticKey = UUID().uuidString
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var repair = try XCTUnwrap(document["textRepair"] as? [String: Any])
        repair["apiKey"] = syntheticKey
        document["textRepair"] = repair
        try JSONSerialization.data(withJSONObject: document).write(to: file)
        settings.reload()
        settings.configuration.textRepair.mode = .off
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains("apiKey"))
        XCTAssertFalse(saved.contains(syntheticKey))
    }

    @MainActor func testUnknownFocusAndSecureTargetsCannotAcquirePermission() {
        var settings = DictationConfiguration()
        settings.textRepair.mode = .cloud
        for wasSecure in [true, false] {
            let target = InsertionTarget(processIdentifier: 1, applicationName: "Example", bundleIdentifier: "example.app",
                                         focusedElement: nil, wasSecure: wasSecure)
            XCTAssertEqual(TranscriptRepairPermission.current(for: target, configuration: settings), .init())
        }
        XCTAssertEqual(TranscriptRepairPermission.current(for: nil, configuration: settings), .init())
    }

    @MainActor func testAIPaneKeepsKeysInSheetsAndStaysWithinTheWindowLimits() throws {
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials())
        let settings = DictationSettings(fileURL: try settingsFile(), modelCatalogs: store)
        let tabs = SettingsTabViewController(presentation: SettingsPresentation(settings: settings, availability: .available), initialPane: .ai)
        let window = SettingsWindowController.makeWindow(tabs)
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func settle() {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            tabs.fitWindow()
            window.layoutIfNeeded()
        }
        func routeMenus() -> [String: NSPopUpButton] {
            Dictionary(descendants(tabs.view).compactMap { view -> (String, NSPopUpButton)? in
                guard let button = view as? NSPopUpButton, let label = button.accessibilityLabel(),
                      ["Repair", "Edit selection"].contains(label) else { return nil }
                return (label, button)
            }, uniquingKeysWith: { first, _ in first })
        }
        settle()
        XCTAssertEqual(window.title, "AI")
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).width, SettingsPaneRoot.width)
        XCTAssertEqual(routeMenus()["Repair"]?.titleOfSelectedItem, "Apple Intelligence")
        XCTAssertEqual(routeMenus()["Edit selection"]?.titleOfSelectedItem, "Same as Repair")
        let firstRunHeight = window.frame.height
        // A cloud route, a custom server and a long exclusion list still keep every key field inside a sheet.
        settings.configuration.setRoute(.model(CloudRepairProvider.anthropic.endpoint()!, ""), for: .repair)
        settings.configuration.addCustomServer("http://localhost:11434/v1")
        settings.configuration.textRepair.excludedApplications = [
            "com.apple.TextEdit", "com.apple.Safari", "com.apple.Notes", "com.apple.calculator", "com.apple.Preview", "com.apple.mail",
        ]
        settle()
        XCTAssertFalse(descendants(tabs.view).contains { $0 is NSSecureTextField })
        // Without a catalog the recommended model is named by its ID.
        XCTAssertEqual(routeMenus()["Repair"]?.titleOfSelectedItem, "claude-haiku-5-5")
        XCTAssertGreaterThanOrEqual(window.frame.height, firstRunHeight)
        XCTAssertLessThanOrEqual(window.contentRect(forFrameRect: window.frame).height, SettingsPaneRoot.maximumHeight + 0.5)
        XCTAssertEqual(window.contentRect(forFrameRect: window.frame).width, SettingsPaneRoot.width)
        settings.configuration.setRoute(.appleIntelligence, for: .repair)
        settle()
        XCTAssertEqual(settings.configuration.customServers, ["http://localhost:11434/v1"])
    }

    @MainActor func testEachTabFitsTheWindowToItselfWithTheTopEdgeInPlace() throws {
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials())
        let settings = DictationSettings(fileURL: try settingsFile(), modelCatalogs: store)
        let tabs = SettingsTabViewController(presentation: SettingsPresentation(settings: settings, availability: .available), initialPane: .general)
        let window = SettingsWindowController.makeWindow(tabs)
        defer { window.close() }
        func settle() {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            tabs.fitWindow()
            window.layoutIfNeeded()
        }
        settle()
        let top = window.frame.maxY, left = window.frame.minX
        var heights: [SettingsPane: CGFloat] = [:]
        for pane in SettingsPane.allCases.reversed() + [.general] {
            tabs.select(pane)
            settle()
            XCTAssertEqual(window.title, pane.title)
            XCTAssertEqual(window.toolbar?.selectedItemIdentifier?.rawValue, pane.rawValue)
            // A Retina window frame rounds to half points, so the content can differ from the preferred size by 0.5.
            let content = window.contentRect(forFrameRect: window.frame).size
            XCTAssertEqual(content.width, SettingsPaneRoot.width)
            XCTAssertEqual(content.height, tabs.preferredContentSize.height, accuracy: 1)
            XCTAssertLessThanOrEqual(content.height, SettingsPaneRoot.maximumHeight + 0.5)
            XCTAssertEqual(window.frame.maxY, top, accuracy: 0.5, "The top edge stays in place")
            XCTAssertEqual(window.frame.minX, left, accuracy: 0.5)
            // Grouped rows keep every control inside the content, with the form's margin on each side.
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let popUps = descendants(tabs.view).compactMap { $0 as? NSPopUpButton }.filter { !$0.isHiddenOrHasHiddenAncestor }
            for popUp in popUps {
                let frame = popUp.convert(popUp.bounds, to: tabs.view)
                XCTAssertGreaterThanOrEqual(frame.minX, 0, "\(pane)")
                XCTAssertLessThanOrEqual(frame.maxX, SettingsPaneRoot.width - 16, "\(pane)")
            }
            if pane == .general, let first = popUps.first {
                let trailing = first.convert(first.bounds, to: tabs.view).maxX
                for popUp in popUps { XCTAssertEqual(popUp.convert(popUp.bounds, to: tabs.view).maxX, trailing, accuracy: 1, "Menus share a trailing edge") }
            }
            if let earlier = heights[pane] { XCTAssertEqual(content.height, earlier, accuracy: 1, "A pane keeps its height") }
            heights[pane] = content.height
        }
        let general = try XCTUnwrap(heights[.general]), history = try XCTUnwrap(heights[.history])
        XCTAssertLessThan(general, 600, "General fits without scrolling on a small screen")
        XCTAssertLessThan(history, general / 2, "History shrinks to its two sections")
        XCTAssertEqual(window.toolbar?.items.map(\.label), SettingsPane.allCases.map(\.title))
    }

    @MainActor func testLongListsScrollInsideTheirSectionsAndTheWindowNeverOverflows() throws {
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials())
        let settings = DictationSettings(fileURL: try settingsFile(), modelCatalogs: store)
        for index in 0..<12 { settings.configuration.profiles.overrides["com.example.rule\(index)"] = .chat }
        settings.configuration.textRepair.excludedApplications = Set((0..<8).map { "com.example.excluded\($0)" })
        // Six providers: two built-in providers in use and four custom servers.
        settings.configuration.setRoute(.model(CloudRepairProvider.anthropic.endpoint()!, ""), for: .repair)
        settings.configuration.setRoute(.model(CloudRepairProvider.openai.endpoint()!, ""), for: .selectionEdit)
        for port in [8080, 8081, 8082, 8083] { settings.configuration.addCustomServer("http://localhost:\(port)/v1") }
        let tabs = SettingsTabViewController(presentation: SettingsPresentation(settings: settings, availability: .available), initialPane: .text)
        let window = SettingsWindowController.makeWindow(tabs)
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func settle() {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            tabs.fitWindow()
            window.layoutIfNeeded()
        }
        for pane in SettingsPane.allCases {
            tabs.select(pane)
            settle()
            let content = window.contentRect(forFrameRect: window.frame).size
            XCTAssertLessThan(content.height, SettingsPaneRoot.maximumHeight, "\(pane) fits below the maximum height")
            let scrollViews = descendants(tabs.view).compactMap { $0 as? NSScrollView }
            // The first scroll view in the tree is the form's own.
            let form = try XCTUnwrap(scrollViews.first, "\(pane)")
            let document = try XCTUnwrap(form.documentView, "\(pane)")
            XCTAssertLessThanOrEqual(document.frame.height, form.contentView.bounds.height + 1, "\(pane) never scrolls as a whole")
            XCTAssertTrue(form.verticalScroller == nil || form.verticalScroller!.isHidden || !form.hasVerticalScroller,
                          "\(pane) shows no scroll bar")
            if pane == .text || pane == .ai {
                let lists = scrollViews.dropFirst().filter { !$0.isHiddenOrHasHiddenAncestor }
                XCTAssertEqual(lists.count, pane == .text ? 1 : 2, "\(pane) scrolls each long list inside its section")
                for list in lists { XCTAssertTrue(list.verticalScroller == nil || list.verticalScroller!.isHidden || !list.hasVerticalScroller) }
            }
        }
    }

    func testBoundedListsFitShortListsAndShowHalfARowPastTheLimit() {
        let row: CGFloat = 40, separator = SettingsListMetrics.separatorHeight
        XCTAssertEqual(SettingsListMetrics.listHeight(rowCount: 0, rowHeight: row), 0)
        XCTAssertEqual(SettingsListMetrics.listHeight(rowCount: 1, rowHeight: row), row)
        XCTAssertEqual(SettingsListMetrics.listHeight(rowCount: 4, rowHeight: row), 4 * row + 3 * separator, "Four rows show whole")
        let capped = 4 * row + 4 * separator + row / 2
        XCTAssertEqual(SettingsListMetrics.listHeight(rowCount: 5, rowHeight: row), capped)
        XCTAssertEqual(SettingsListMetrics.listHeight(rowCount: 12, rowHeight: row), capped, "A longer list keeps its height")
        XCTAssertEqual(SettingsListMetrics.listHeight(rowCount: 4, rowHeight: row, visibleRowLimit: 3), 3 * row + 3 * separator + row / 2)
    }

    @MainActor func testFittedHeightClampsToTheMaximum() {
        XCTAssertEqual(SettingsPaneRoot.fittedHeight(0), 1)
        XCTAssertEqual(SettingsPaneRoot.fittedHeight(240.2), 241)
        XCTAssertEqual(SettingsPaneRoot.fittedHeight(5000), SettingsPaneRoot.maximumHeight)
    }

    func testLegacyModeMigrationPreservesEachConsentCombination() throws {
        for (local, cloud, mode, fallback): (Bool, Bool, TextRepairMode, Bool) in [
            (false, false, .off, true), (true, false, .appleIntelligence, true),
            (false, true, .cloud, false), (true, true, .cloud, true)
        ] {
            let data = try JSONSerialization.data(withJSONObject: ["localEnabled": local, "cloudEnabled": cloud,
                "provider": "openai", "model": "gpt-6-luna"] as [String: Any])
            let settings = try JSONDecoder().decode(TextRepairConfiguration.self, from: data)
            XCTAssertEqual(settings.mode, mode)
            XCTAssertEqual(settings.offlineFallback, fallback)
            XCTAssertEqual(settings.modelID, "")
        }
    }

    @MainActor func testEffectiveConsentAndCustomOriginChange() {
        let target = InsertionTarget(processIdentifier: 1, applicationName: "Editor", bundleIdentifier: "example.editor", focusedElement: nil)
        var configuration = DictationConfiguration()
        func consent(_ availability: AppleIntelligenceAvailability = .available) -> TranscriptRepairPermission {
            .consent(for: target, configuration: configuration, availability: availability)
        }
        XCTAssertEqual(consent(.unsupported), .init(cleanupTagger: true))
        XCTAssertEqual(consent(), .init(local: true, cleanupTagger: true))
        configuration.textRepair.mode = .off
        XCTAssertEqual(consent(), .init())
        configuration.textRepair.mode = .cloud
        configuration.textRepair.provider = .custom
        configuration.textRepair.baseURL = "http://localhost:8000/v1"
        let ceiling = consent()
        XCTAssertTrue(ceiling.local)
        XCTAssertNotNil(ceiling.cloud)
        configuration.textRepair.offlineFallback = false
        XCTAssertFalse(consent().local)
        configuration.textRepair.baseURL = "http://localhost:8001/v1"
        XCTAssertNil(ceiling.intersection(with: consent()).cloud)
        configuration.textRepair.excludedApplications = ["example.editor"]
        XCTAssertEqual(consent(), .init())
    }

    func testChangingProviderOrEnablingCloudAfterRecordingDoesNotGrantNewConsent() {
        let original = TranscriptRepairPermission(local: true, cloud: nil)
        let cloud = TranscriptRepairPermission(local: true, cloud: .init(endpoint: CloudRepairProvider.openai.endpoint()!, modelPreference: ""))
        let switched = TranscriptRepairPermission(local: false, cloud: .init(endpoint: CloudRepairProvider.anthropic.endpoint()!, modelPreference: ""))
        XCTAssertEqual(original.intersection(with: cloud), original)
        XCTAssertEqual(cloud.intersection(with: original), original)
        XCTAssertEqual(cloud.intersection(with: switched), .init())
    }

    @MainActor func testTaggerUsesOnlyEligibleDictationTargetsAndRequiresContinuousConsent() {
        let target = InsertionTarget(processIdentifier: 1, applicationName: "Editor", bundleIdentifier: "example.editor",
                                     focusedElement: nil)
        var configuration = DictationConfiguration()
        func permission() -> TranscriptRepairPermission {
            .consent(for: target, configuration: configuration, availability: .unsupported)
        }
        let original = permission()
        XCTAssertTrue(original.cleanupTagger)
        for profile in [TranscriptProfile.code, .terminal, .suppressed] {
            configuration.profiles.overrides["example.editor"] = profile
            XCTAssertFalse(original.intersection(with: permission()).cleanupTagger)
        }
        configuration.profiles.overrides["example.editor"] = .chat
        XCTAssertTrue(permission().cleanupTagger)
        configuration.textRepair.mode = .cloud
        XCTAssertFalse(permission().cleanupTagger)
        configuration.textRepair.mode = .appleIntelligence
        configuration.textRepair.excludedApplications = ["example.editor"]
        XCTAssertFalse(permission().cleanupTagger)
        configuration.textRepair.excludedApplications = []
        configuration.textRepair.mode = .off
        XCTAssertFalse(permission().intersection(with: original).cleanupTagger)
    }
}

struct EmptyCredentials: RepairSecretStoring {
    func key(for account: RepairCredentialAccount) -> String? { nil }
    func save(_ key: String, for account: RepairCredentialAccount) { XCTFail("Unexpected credential write") }
    func remove(for account: RepairCredentialAccount) { XCTFail("Unexpected credential removal") }
}
