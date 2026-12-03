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

    @MainActor func testExpandedSettingsFitNarrowDisplaysAndRespondToRepairMode() throws {
        let store = CloudModelCatalogStore(fileURL: nil, secrets: EmptyCredentials())
        let settings = DictationSettings(fileURL: try settingsFile(), modelCatalogs: store)
        let hosting = NSHostingController(rootView: SettingsView(settings: settings, availability: .available, initialPane: .modelsAndRepair))
        hosting.sizingOptions = []
        let window = SettingsWindowController.makeWindow(hosting)
        defer { window.close() }
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        func settle() {
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            window.layoutIfNeeded()
        }
        settings.configuration.textRepair.mode = .off
        settle()
        XCTAssertEqual(window.frame.size, NSSize(width: 680, height: 500))
        XCTAssertFalse(descendants(hosting.view).contains { $0 is NSSecureTextField })
        settings.configuration.textRepair.mode = .cloud
        settle()
        XCTAssertTrue(descendants(hosting.view).contains { $0 is NSSecureTextField })
        let presetFieldCount = descendants(hosting.view).compactMap { $0 as? NSTextField }.filter(\.isEditable).count
        settings.configuration.textRepair.provider = .custom
        settle()
        let fields = descendants(hosting.view).compactMap { $0 as? NSTextField }
        XCTAssertGreaterThan(fields.filter(\.isEditable).count, presetFieldCount)
        settings.configuration.textRepair.mode = .off
        settle()
        XCTAssertFalse(descendants(hosting.view).contains { $0 is NSSecureTextField })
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
        XCTAssertEqual(consent(.unsupported), .init())
        XCTAssertEqual(consent(), .init(local: true))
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
}

struct EmptyCredentials: RepairSecretStoring {
    func key(for account: RepairCredentialAccount) -> String? { nil }
    func save(_ key: String, for account: RepairCredentialAccount) { XCTFail("Unexpected credential write") }
    func remove(for account: RepairCredentialAccount) { XCTFail("Unexpected credential removal") }
}
