import Carbon.HIToolbox
import DictationCore
import TextProcessing
import XCTest
@testable import LocalDictation

@MainActor final class ContextVocabularyTests: XCTestCase {
    private func pipeline() throws -> (TranscriptPipeline, DictationSettings) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"))
        let vocabularyFile = directory.appendingPathComponent("vocabulary.json")
        try VocabularyCorrections().save(to: vocabularyFile)
        return (TranscriptPipeline(settings: settings, vocabularyURL: vocabularyFile), settings)
    }

    private func target(_ bundleIdentifier: String, wasSecure: Bool = false) -> InsertionTarget {
        InsertionTarget(processIdentifier: 4242, applicationName: "App", bundleIdentifier: bundleIdentifier, focusedElement: nil,
                        wasSecure: wasSecure)
    }

    // MARK: Undo block pairs

    func testUndoingABoostedSwapBlocksItForTheNextDictation() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        let boosted = [VocabularyBoostReplacement(original: "super base", term: "Supabase")]
        let edit = ObservedEdit(before: "we use Supabase today", after: "we use super base today", beginsField: true)
        pipeline.learnCorrections(from: edit, applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
                                  lexicon: WordLexicon(words: ["we", "use", "super", "base", "today"]), boostedReplacements: boosted)
        let stored = settings.learnedCorrections.corrections.blockedBoosts
        XCTAssertEqual(stored.map(\.term), ["Supabase"])
        // The next dictation's booster gets the block list built from the store, as `DictationController` builds it.
        let blockList = VocabularyBoostBlockList(stored.map { VocabularyBoostReplacement(original: $0.original, term: $0.term) })
        XCTAssertFalse(blockList.permits(original: "super base", term: "Supabase"))
        XCTAssertTrue(blockList.permits(original: "data base", term: "Database"))
    }

    func testNothingIsBlockedWhileLearningIsOff() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        let edit = ObservedEdit(before: "we use Supabase today", after: "we use super base today", beginsField: true)
        XCTAssertNil(pipeline.learnCorrections(from: edit, applicationName: nil, bundleIdentifier: nil,
                                               boostedReplacements: [.init(original: "super base", term: "Supabase")]))
        XCTAssertTrue(settings.learnedCorrections.corrections.blockedBoosts.isEmpty)
    }

    // MARK: Privacy

    func testHarvestingIsOffForPasswordManagersSecureFieldsSuppressedAndExcludedApps() {
        var configuration = DictationConfiguration()
        configuration.profiles.overrides["com.example.private"] = .suppressed
        configuration.textRepair.excludedApplications = ["com.example.excluded"]
        let learned = LearnedCorrections()
        for blocked in [target("com.1password.1password"), target("com.apple.TextEdit", wasSecure: true), target("com.example.private"),
                        target("com.example.excluded")] {
            let request = ContextVocabularyHarvester.request(for: blocked, configuration: configuration, learned: learned, manualTerms: ["Codex"])
            XCTAssertFalse(request.harvestsScreen, blocked.bundleIdentifier ?? "")
            XCTAssertFalse(request.harvestsDeveloper, blocked.bundleIdentifier ?? "")
            XCTAssertEqual(request.personalTerms, ["Codex"])
        }
        let none = ContextVocabularyHarvester.request(for: nil, configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertFalse(none.harvestsScreen)
    }

    func testDeveloperTierRunsOnlyInCodeEditorsAndTerminals() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "another application holds Secure Event Input")
        let configuration = DictationConfiguration()
        let learned = LearnedCorrections()
        let editor = ContextVocabularyHarvester.request(for: target("com.microsoft.VSCode"), configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertTrue(editor.harvestsScreen)
        XCTAssertTrue(editor.harvestsDeveloper)
        let terminal = ContextVocabularyHarvester.request(for: target("com.mitchellh.ghostty"), configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertTrue(terminal.harvestsDeveloper)
        let notes = ContextVocabularyHarvester.request(for: target("com.apple.Notes"), configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertTrue(notes.harvestsScreen)
        XCTAssertFalse(notes.harvestsDeveloper)
    }

    func testBlockedHarvestReturnsOnlyRankedPersonalTerms() {
        let request = ContextVocabularyRequest(
            processIdentifier: 0, bundleIdentifier: nil, focusedElement: nil, harvestsScreen: false, harvestsDeveloper: false,
            personalTerms: ["Codex", "codex", "Supabase", "Kioxia"], excludedTerms: ["kioxia"])
        XCTAssertEqual(ContextVocabularyHarvester.harvest(request), ["Codex", "Supabase"])
    }

    func testPersonalTermsPutSameApplicationLearnedTermsBeforeManualOnes() {
        let learned = LearnedCorrections(corrections: [
            .init(mishearing: "codec", canonical: "Codex", observations: 4, isActive: true, applicationBundleIdentifier: "com.apple.Notes"),
            .init(mishearing: "super base", canonical: "Supabase", observations: 1, isActive: true, applicationBundleIdentifier: "com.apple.TextEdit"),
        ])
        let request = ContextVocabularyHarvester.request(
            for: target("com.apple.TextEdit"), configuration: DictationConfiguration(), learned: learned, manualTerms: ["Kioxia"])
        XCTAssertEqual(request.personalTerms, ["Supabase", "Codex", "Kioxia"])
    }

    // MARK: Voice snippets

    func testSettingsWithoutSnippetsStillRead() throws {
        let configuration = try JSONDecoder().decode(DictationConfiguration.self, from: Data(#"{"keepsHistory": true}"#.utf8))
        XCTAssertEqual(configuration.voiceSnippets, [])
        XCTAssertEqual(configuration.invalidKeys, [])
    }

    func testSnippetsRoundTripThroughSettings() throws {
        var configuration = DictationConfiguration()
        configuration.voiceSnippets = [VoiceSnippet(trigger: "my calendly", expansion: "https://calendly.com/example")]
        let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(decoded.voiceSnippets, configuration.voiceSnippets)
    }

    func testPipelineExpandsSnippetsButRepairSeesThePhrase() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.profiles.defaultProfile = .chat
        settings.configuration.voiceSnippets = [VoiceSnippet(trigger: "my calendly", expansion: "https://calendly.com/example")]
        let prepared = pipeline.prepare("my calendly", bundleIdentifier: "com.apple.Notes")
        XCTAssertEqual(prepared.finalText, "https://calendly.com/example")
        XCTAssertEqual(prepared.unexpandedText, "My calendly.")
        XCTAssertEqual(pipeline.prepare("book my calendly please", bundleIdentifier: "com.apple.Notes").finalText,
                       "Book https://calendly.com/example please.")
    }
}
