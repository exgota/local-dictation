import XCTest

@testable import TextProcessing

final class BoostReversalTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func findings(_ before: String, _ after: String) -> [CorrectionFinding] {
        CorrectionExtractor.findings(before: before, after: after, lexicon: correctionTestLexicon)
    }

    func testRevertingABoostedTermBlocksThePair() {
        var learned = LearnedCorrections()
        let boosted = [LearnedCorrections.BlockedBoost(term: "Supabase", original: "super base")]
        let added = learned.recordBoostReversals(findings("we use Supabase today", "we use super base today"), boosted: boosted, at: start)
        XCTAssertEqual(added, 1)
        XCTAssertEqual(learned.blockedBoosts.map(\.term), ["Supabase"])
        XCTAssertEqual(learned.blockedBoosts.map(\.original), ["super base"])
        // The same reversal again blocks nothing new.
        XCTAssertEqual(learned.recordBoostReversals(findings("we use Supabase today", "we use super base today"), boosted: boosted), 0)
    }

    func testDeletingOrRetypingABoostedTermBlocksIt() {
        var learned = LearnedCorrections()
        let boosted = [LearnedCorrections.BlockedBoost(term: "Kustomer", original: "customer")]
        XCTAssertEqual(learned.recordBoostReversals(findings("call the Kustomer team today", "call the client team today"), boosted: boosted), 1)
    }

    func testEditsElsewhereDoNotBlock() {
        var learned = LearnedCorrections()
        let boosted = [LearnedCorrections.BlockedBoost(term: "Supabase", original: "super base")]
        XCTAssertEqual(learned.recordBoostReversals(findings("we use Supabase today", "we use Supabase tomorrow"), boosted: boosted), 0)
        XCTAssertEqual(learned.recordBoostReversals(findings("please open codec today", "please open codex today"), boosted: []), 0)
        XCTAssertTrue(learned.blockedBoosts.isEmpty)
    }

    func testFileWithoutBlockedBoostsStillReads() throws {
        let json = #"{"version": 1, "corrections": []}"#
        let decoded = try JSONDecoder().decode(LearnedCorrections.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.blockedBoosts, [])
    }

    func testBlockedBoostsRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let learned = LearnedCorrections(blockedBoosts: [.init(term: "Supabase", original: "super base", blocked: start)])
        try learned.save(to: url)
        XCTAssertEqual(try LearnedCorrections.load(from: url), learned)
    }

    func testBoostingTermsPreferTheSameApplication() {
        let learned = LearnedCorrections(corrections: [
            .init(mishearing: "codec", canonical: "Codex", observations: 5, isActive: true, applicationBundleIdentifier: "com.apple.Notes"),
            .init(mishearing: "super base", canonical: "Supabase", observations: 1, isActive: true, applicationBundleIdentifier: "com.microsoft.VSCode"),
            .init(mishearing: "ex why zee", canonical: "XYZ", observations: 9, isActive: false),
        ])
        XCTAssertEqual(learned.boostingTerms(preferringApplication: "com.microsoft.vscode"), ["Supabase", "Codex"])
        XCTAssertEqual(learned.boostingTerms(preferringApplication: nil), ["Codex", "Supabase"])
    }
}
