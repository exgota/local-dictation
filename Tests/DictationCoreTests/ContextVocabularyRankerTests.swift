import XCTest

@testable import DictationCore

final class ContextVocabularyRankerTests: XCTestCase {
    private func terms(_ prefix: String, _ count: Int) -> [String] { (1...count).map { "\(prefix)\($0)" } }
    private let ordinary: Set<String> = ["settings", "inbox", "general", "apple", "tuesday", "harbor", "lighthouse", "local", "dictation", "context", "harvesting", "cursor", "spacing", "snippets", "main", "readme"]
    private var isOrdinaryWord: (String) -> Bool { { [ordinary] in ordinary.contains($0) } }

    func testResultNeverExceedsTheCapOfTwentyFive() {
        let ranked = ContextVocabularyRanker.rank(.init(screen: terms("Screen", 40), developer: terms("Dev", 40), personal: terms("Mine", 40)))
        XCTAssertEqual(ranked.count, 25)
        XCTAssertEqual(ContextVocabularyRanker.Budget.standard.total, ContextVocabularyExtractor.defaultMaxTerms)
    }

    func testEachTierGetsItsGuaranteedSlots() {
        let ranked = ContextVocabularyRanker.rank(.init(screen: terms("Screen", 40), developer: terms("Dev", 40), personal: terms("Mine", 40)))
        XCTAssertEqual(ranked.filter { $0.hasPrefix("Screen") }.count, 12 + 1)
        XCTAssertEqual(ranked.filter { $0.hasPrefix("Dev") }.count, 6 + 1)
        XCTAssertEqual(ranked.filter { $0.hasPrefix("Mine") }.count, 5)
        // The two spare slots go by rank, screen first at equal rank.
        XCTAssertTrue(ranked.contains("Screen13"))
        XCTAssertTrue(ranked.contains("Dev7"))
    }

    func testTermsInTwoOrMoreTiersComeFirst() {
        let ranked = ContextVocabularyRanker.rank(.init(
            screen: terms("Screen", 20) + ["FluidAudio"], developer: ["Parakeet", "FluidAudio"], personal: ["Supabase", "parakeet"]))
        // Both appear in two tiers; "parakeet" ranks higher in its best tier and keeps the user's spelling.
        XCTAssertEqual(Array(ranked.prefix(2)), ["parakeet", "FluidAudio"])
    }

    func testUserSpellingWinsForSharedTerms() {
        let ranked = ContextVocabularyRanker.rank(.init(screen: ["SUPABASE"], developer: [], personal: ["Supabase"]))
        XCTAssertEqual(ranked, ["Supabase"])
    }

    func testEmptyDeveloperTierSpillsItsSlotsToTheScreen() {
        let ranked = ContextVocabularyRanker.rank(.init(screen: terms("Screen", 40), developer: [], personal: terms("Mine", 3)))
        XCTAssertEqual(ranked.count, 25)
        XCTAssertEqual(ranked.filter { $0.hasPrefix("Screen") }.count, 22)
        XCTAssertEqual(ranked.filter { $0.hasPrefix("Mine") }.count, 3)
    }

    func testUnusedPersonalSlotsSpillOver() {
        let ranked = ContextVocabularyRanker.rank(.init(screen: terms("Screen", 40), developer: terms("Dev", 40), personal: []))
        XCTAssertEqual(ranked.count, 25)
    }

    func testExcludedAndRepeatedTermsAreDropped() {
        let ranked = ContextVocabularyRanker.rank(
            .init(screen: ["Kioxia", "kioxia", "Vorrel"], developer: [], personal: ["Codex"]), excludedTerms: ["VORREL"])
        XCTAssertEqual(Set(ranked), ["Kioxia", "Codex"])
    }

    func testZeroBudgetReturnsNothing() {
        XCTAssertEqual(ContextVocabularyRanker.rank(.init(screen: ["Kioxia"]), budget: .init(total: 0)), [])
    }

    // MARK: Tier 1 filtering

    func testScreenTermsDropInterfaceChromeAndKeepNames() {
        let texts = ["Settings — General", "Inbox (3)", "Meeting notes with Kioxia about the FluidAudio rollout and the parakeet_ctc model"]
        let terms = ContextVocabularyExtractor.screenTerms(in: texts, isOrdinaryWord: isOrdinaryWord)
        XCTAssertTrue(terms.contains("Kioxia"))
        XCTAssertTrue(terms.contains("FluidAudio"))
        XCTAssertTrue(terms.contains("parakeet_ctc"))
        XCTAssertFalse(terms.contains("Settings"))
        XCTAssertFalse(terms.contains("General"))
        XCTAssertFalse(terms.contains("Inbox"))
    }

    func testCapitalizedDictionaryWordNeedsTwoMidSentenceCapitals() {
        let once = ContextVocabularyExtractor.screenTerms(in: ["We met at Harbor today."], isOrdinaryWord: isOrdinaryWord)
        XCTAssertFalse(once.contains("Harbor"))
        let twice = ContextVocabularyExtractor.screenTerms(
            in: ["We met at Harbor today. The team at Harbor ships on Fridays."], isOrdinaryWord: isOrdinaryWord)
        XCTAssertTrue(twice.contains("Harbor"))
        // Sentence openings do not count, however often they repeat.
        let openings = ContextVocabularyExtractor.screenTerms(
            in: ["Lighthouse is here.\nLighthouse again.\nLighthouse"], isOrdinaryWord: isOrdinaryWord)
        XCTAssertFalse(openings.contains("Lighthouse"))
    }

    func testScreenTermsRespectTheirMaximum() {
        let text = (1...50).map { "Name\($0)x" }.joined(separator: " ")
        XCTAssertEqual(ContextVocabularyExtractor.screenTerms(in: [text], isOrdinaryWord: isOrdinaryWord, maximumCount: 12).count, 12)
    }

    // MARK: Tier 2 filtering

    func testDeveloperTermsComeFromRepositoryBranchAndFileNames() {
        let terms = ContextVocabularyExtractor.developerTerms(
            repositoryName: "local-dictation", branch: "t3/context-harvesting-cursor-spacing-snippets",
            fileNames: ["StreamingTranscription.swift", "CorrectionObserver.swift", "README.md", "main.swift", "a3f9c2e1.patch", "fluid_audio_bridge.py"],
            isOrdinaryWord: isOrdinaryWord)
        // Ordinary words, interface chrome, short parts and commit-like hex names are dropped.
        XCTAssertEqual(terms, ["StreamingTranscription", "CorrectionObserver", "fluid", "audio", "bridge"])
    }
}
