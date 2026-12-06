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
        XCTAssertNil(try JSONDecoder().decode(DictationConfiguration.self, from: Data("{}".utf8)).editChord)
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
