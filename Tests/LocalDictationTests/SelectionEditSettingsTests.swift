import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import TextProcessing
import XCTest
@testable import LocalDictation

final class SelectionEditSettingsTests: XCTestCase {
    private let editChord = KeyChord(keyCode: 14, modifiers: [.control, .option])

    func testStopAndSubmitSettingsDecodeAndReportInvalidValues() throws {
        let decoder = JSONDecoder()
        let older = try decoder.decode(DictationConfiguration.self, from: Data("{}".utf8))
        XCTAssertFalse(older.stopAndSubmitOnCommandReturn)
        XCTAssertEqual(older.invalidKeys, [])
        let invalid = try decoder.decode(DictationConfiguration.self, from: Data(#"{"stopAndSubmitOnCommandReturn":"yes"}"#.utf8))
        XCTAssertFalse(invalid.stopAndSubmitOnCommandReturn)
        XCTAssertEqual(invalid.invalidKeys, ["stopAndSubmitOnCommandReturn"])
        var enabled = older
        enabled.stopAndSubmitOnCommandReturn = true
        let decoded = try decoder.decode(DictationConfiguration.self, from: JSONEncoder().encode(enabled))
        XCTAssertTrue(decoded.hotkeyConfiguration.stopAndSubmitOnCommandReturn)
        XCTAssertTrue(decoded.assignsChord(.commandReturn, toAnotherShortcutThan: .edit))
        enabled.editChord = .commandReturn
        XCTAssertFalse(enabled.hotkeyConfiguration.stopAndSubmitOnCommandReturn)
    }

    func testOlderSettingsFilesDecodeWithEditModeUnassigned() throws {
        let older = Data(#"{"trigger":{"function":{}},"triggerMode":"toggle","repasteChord":{"keyCode":9,"modifiers":6}}"#.utf8)
        let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: older)
        XCTAssertNil(decoded.editChord)
        XCTAssertEqual(decoded.invalidKeys, [])
        XCTAssertNil(decoded.hotkeyConfiguration.editChord)
        XCTAssertNil(decoded.hotkeyConfiguration.editModifierChord)
        XCTAssertEqual(decoded.selectionEdit.mode, .followRepair)
        XCTAssertNil(try JSONDecoder().decode(DictationConfiguration.self, from: Data("{}".utf8)).editChord)
    }

    func testLegacyKeyChordEncodingRemainsUnchanged() throws {
        let json = Data(#"{"editChord":{"keyCode":14,"modifiers":3}}"#.utf8)
        let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: json)
        XCTAssertEqual(decoded.hotkeyConfiguration.editChord, editChord)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        XCTAssertEqual(value["editChord"] as? [String: Int], ["keyCode": 14, "modifiers": 3])
        XCTAssertNil(value["editModifierChord"])
    }

    func testModifierChordRoundTripsAndRefusesSingleOrUnknownModifiers() throws {
        for modifiers: ModifierSet in [[.function, .control], [.function, .option], [.control, .option], [.control, .shift, .command]] {
            var configuration = DictationConfiguration()
            configuration.editModifierChord = try XCTUnwrap(ModifierChord(modifiers))
            let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration))
            XCTAssertEqual(decoded.hotkeyConfiguration.editModifierChord, configuration.editModifierChord)
            XCTAssertNil(decoded.hotkeyConfiguration.editChord)
        }
        for invalid in [0, 1, 16, 47] {
            let decoded = try JSONDecoder().decode(DictationConfiguration.self,
                from: Data("{\"editModifierChord\":\(invalid)}".utf8))
            XCTAssertNil(decoded.hotkeyConfiguration.editModifierChord)
            XCTAssertEqual(decoded.invalidKeys, ["editModifierChord"])
        }
    }

    func testIndependentSelectionCloudConfigurationRoundTrips() throws {
        var configuration = DictationConfiguration()
        configuration.textRepair.mode = .off
        configuration.selectionEdit.mode = .cloud
        configuration.selectionEdit.provider = .custom
        configuration.selectionEdit.baseURL = "https://selection.example/v1"
        configuration.selectionEdit.modelID = "quick-edit"
        configuration.selectionEdit.offlineFallback = false
        XCTAssertEqual(try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration)), configuration)

        let missingProvider = Data(#"{"textRepair":{"mode":"cloud","provider":"anthropic"},"selectionEdit":{"mode":"cloud"}}"#.utf8)
        let repaired = try JSONDecoder().decode(DictationConfiguration.self, from: missingProvider)
        XCTAssertEqual(repaired.invalidKeys, ["selectionEdit"])
        XCTAssertEqual(repaired.selectionEdit.mode, .appleIntelligence)
        XCTAssertEqual(repaired.textRepair.mode, .cloud)
    }

    func testEditChordRoundTripsAndReachesTheHotkeys() throws {
        var configuration = DictationConfiguration()
        configuration.editChord = editChord
        let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(decoded.editChord, editChord)
        XCTAssertEqual(decoded.hotkeyConfiguration.editChord, editChord)
        XCTAssertEqual(decoded, configuration)
    }

    func testUnreadableEditChordFallsBackToUnassignedAndIsReported() throws {
        let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: Data(#"{"editChord":"ctrl-e"}"#.utf8))
        XCTAssertNil(decoded.editChord)
        XCTAssertEqual(decoded.invalidKeys, ["editChord"])
        let cleared = try JSONDecoder().decode(DictationConfiguration.self, from: Data(#"{"editChord":null}"#.utf8))
        XCTAssertNil(cleared.editChord)
        XCTAssertEqual(cleared.invalidKeys, [])
    }

    func testEditChordConflictsWithOtherShortcuts() {
        var configuration = DictationConfiguration()
        configuration.editChord = editChord
        XCTAssertTrue(configuration.assignsChord(editChord, toAnotherShortcutThan: .repaste))
        XCTAssertTrue(configuration.assignsChord(editChord, toAnotherShortcutThan: .pause))
        XCTAssertTrue(configuration.assignsChord(editChord, toAnotherShortcutThan: .dictation))
        XCTAssertFalse(configuration.assignsChord(editChord, toAnotherShortcutThan: .edit))
        XCTAssertTrue(configuration.assignsChord(.defaultRepaste, toAnotherShortcutThan: .edit))
        configuration.trigger = .key(KeyChord(keyCode: 105, modifiers: []))
        XCTAssertTrue(configuration.assignsChord(KeyChord(keyCode: 105, modifiers: []), toAnotherShortcutThan: .edit))
    }

    func testDefaultsAssignNoEditChord() {
        let configuration = DictationConfiguration()
        XCTAssertNil(configuration.editChord)
        XCTAssertFalse(configuration.assignsChord(editChord, toAnotherShortcutThan: .edit))
    }

    // MARK: Backends

    func testBackendPlanPutsConsentedCloudFirst() throws {
        let endpoint = try XCTUnwrap(CloudRepairProvider.anthropic.endpoint())
        let destination = TranscriptRepairPermission.Destination(endpoint: endpoint, modelPreference: "")
        XCTAssertEqual(SelectionEditBackend.plan(cloud: destination, localAvailability: .available),
                       [.cloud(destination), .appleIntelligence])
        XCTAssertEqual(SelectionEditBackend.plan(cloud: destination, localAvailability: .unsupported), [.cloud(destination)])
        XCTAssertEqual(SelectionEditBackend.plan(cloud: nil, localAvailability: .available), [.appleIntelligence])
        XCTAssertEqual(SelectionEditBackend.plan(cloud: nil, localAvailability: .preparing), [])
    }

    @MainActor func testCloudEditingRequiresCloudConsentForTheApplication() throws {
        var configuration = DictationConfiguration()
        configuration.textRepair.mode = .appleIntelligence
        let target = InsertionTarget(processIdentifier: 1, applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
                                     focusedElement: nil)
        XCTAssertNil(TranscriptRepairPermission.consent(for: target, configuration: configuration, availability: .available).cloud)
        configuration.textRepair.mode = .cloud
        configuration.textRepair.provider = .anthropic
        XCTAssertNotNil(TranscriptRepairPermission.consent(for: target, configuration: configuration, availability: .available).cloud)
        configuration.textRepair.excludedApplications = ["com.apple.notes"]
        XCTAssertNil(TranscriptRepairPermission.consent(for: target, configuration: configuration, availability: .available).cloud)
    }

    // MARK: Where Edit Mode runs

    @MainActor func testEditCloudAndRepairPermissionsAreIndependentForTheSameVerifiedField() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "another application holds Secure Event Input")
        var configuration = DictationConfiguration()
        configuration.selectionEdit.mode = .cloud
        configuration.selectionEdit.provider = .anthropic
        configuration.selectionEdit.modelID = "claude-sonnet-5-5"
        configuration.selectionEdit.offlineFallback = false
        let field = AXUIElementCreateApplication(1)
        let notes = target("com.apple.Notes")
        func current(_ purpose: TextModelPurpose) -> TranscriptRepairPermission {
            .current(for: notes, configuration: configuration, purpose: purpose, availability: .available,
                     resolve: { _ in field }, isUnprotected: { _ in true })
        }
        for (mode, permitsLocal): (TextRepairMode, Bool) in [(.off, false), (.appleIntelligence, true)] {
            configuration.textRepair.mode = mode
            XCTAssertEqual(current(.repair), .init(local: permitsLocal, cleanupTagger: permitsLocal))
            let selection = current(.selectionEdit)
            XCTAssertFalse(selection.local)
            XCTAssertEqual(selection.cloud?.endpoint.provider, .anthropic)
            XCTAssertEqual(selection.cloud?.modelPreference, "claude-sonnet-5-5")
        }
        configuration.selectionEdit.offlineFallback = true
        XCTAssertTrue(current(.selectionEdit).local)

        configuration.textRepair.mode = .cloud
        configuration.textRepair.provider = .openai
        configuration.textRepair.modelID = "dictation-model"
        XCTAssertEqual(current(.repair).cloud?.modelPreference, "dictation-model")
        XCTAssertEqual(current(.selectionEdit).cloud?.modelPreference, "claude-sonnet-5-5")
        configuration.selectionEdit.mode = .appleIntelligence
        XCTAssertEqual(current(.selectionEdit), .init(local: true))
        configuration.selectionEdit.mode = .followRepair
        XCTAssertEqual(current(.selectionEdit).cloud, current(.repair).cloud)
        configuration.textRepair.mode = .off
        XCTAssertEqual(current(.selectionEdit), .init(local: true), "Older Edit shortcuts work on-device even with Repair off")
    }

    @MainActor func testSelectionCloudCannotUseProtectedOrUnverifiedTargets() throws {
        var configuration = DictationConfiguration()
        configuration.textRepair.mode = .off
        configuration.textRepair.excludedApplications = ["com.example.PRIVATE"]
        configuration.selectionEdit.mode = .cloud
        configuration.profiles.overrides["com.apple.Terminal"] = .chat
        configuration.profiles.overrides["com.1password.1password"] = .chat
        let field = AXUIElementCreateApplication(1)
        for protected in [target("com.apple.Notes", secure: true), target("com.example.private"),
                          target("com.apple.Terminal"), target("com.1password.1password")] {
            XCTAssertEqual(TranscriptRepairPermission.current(for: protected, configuration: configuration,
                purpose: .selectionEdit, availability: .available, resolve: { _ in field }, isUnprotected: { _ in true }), .init())
        }
        let notes = target("com.apple.Notes")
        XCTAssertEqual(SelectionCapture.gate(notes, configuration: configuration, secureInput: true), .protectedField)
        XCTAssertEqual(TranscriptRepairPermission.current(for: notes, configuration: configuration, purpose: .selectionEdit,
            availability: .available, resolve: { _ in nil }, isUnprotected: { _ in true }), .init())
        XCTAssertEqual(TranscriptRepairPermission.current(for: notes, configuration: configuration, purpose: .selectionEdit,
            availability: .available, resolve: { _ in field }, isUnprotected: { _ in false }), .init())
    }

    @MainActor func testInvalidSharedExclusionsSuspendIndependentEditCloudConsent() throws {
        let json = Data(#"{"textRepair":{"mode":"off","excludedApplications":null},"selectionEdit":{"mode":"cloud","provider":"openai"}}"#.utf8)
        let configuration = try JSONDecoder().decode(DictationConfiguration.self, from: json)
        XCTAssertEqual(configuration.invalidKeys, ["textRepair"])
        XCTAssertEqual(TranscriptRepairPermission.consent(for: target("com.apple.Notes"), configuration: configuration,
                                                          purpose: .selectionEdit, availability: .available), .init())
    }

    @MainActor private func target(_ bundleIdentifier: String, name: String = "App", secure: Bool = false) -> InsertionTarget {
        InsertionTarget(processIdentifier: 1, applicationName: name, bundleIdentifier: bundleIdentifier, focusedElement: nil,
                        wasSecure: secure)
    }

    @MainActor func testEditModeIsDisabledInTerminalsAndPasswordManagers() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "another application holds Secure Event Input")
        let configuration = DictationConfiguration()
        XCTAssertEqual(SelectionCapture.gate(target("com.apple.Terminal", name: "Terminal"), configuration: configuration),
                       .disabledInApplication("Terminal"))
        XCTAssertEqual(SelectionCapture.gate(target("com.mitchellh.ghostty", name: "Ghostty"), configuration: configuration),
                       .disabledInApplication("Ghostty"))
        XCTAssertEqual(SelectionCapture.gate(target("com.1password.1password", name: "1Password"), configuration: configuration),
                       .disabledInApplication("1Password"))
    }

    @MainActor func testEditModeStaysOnInCodeEditors() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "another application holds Secure Event Input")
        let configuration = DictationConfiguration()
        for editor in ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.dt.Xcode", "dev.zed.Zed", "com.t3tools.t3code"] {
            XCTAssertNil(SelectionCapture.gate(target(editor), configuration: configuration), editor)
        }
    }

    @MainActor func testOverridesCannotOptPasswordManagersInButCanTurnTerminalsOff() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "another application holds Secure Event Input")
        var configuration = DictationConfiguration()
        configuration.profiles.overrides["com.1password.1password"] = .code
        XCTAssertEqual(SelectionCapture.gate(target("com.1password.1password", name: "1Password"), configuration: configuration),
                       .disabledInApplication("1Password"))
        configuration.profiles.overrides["com.microsoft.VSCode"] = .terminal
        XCTAssertEqual(SelectionCapture.gate(target("com.microsoft.VSCode", name: "Code"), configuration: configuration),
                       .disabledInApplication("Code"))
    }

    @MainActor func testSecureFieldsAndThisApplicationAreRefused() throws {
        let configuration = DictationConfiguration()
        XCTAssertEqual(SelectionCapture.gate(target("com.apple.Notes", secure: true), configuration: configuration), .protectedField)
        let own = InsertionTarget(processIdentifier: getpid(), applicationName: "Local Dictation", bundleIdentifier: nil,
                                  focusedElement: nil)
        XCTAssertEqual(SelectionCapture.gate(own, configuration: configuration), .noFocusedField)
    }
}
