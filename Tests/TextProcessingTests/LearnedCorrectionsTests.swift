import XCTest

@testable import TextProcessing

final class LearnedCorrectionsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func findings(_ before: String, _ after: String) -> [CorrectionFinding] {
        CorrectionExtractor.findings(before: before, after: after, lexicon: correctionTestLexicon)
    }

    private var codecFindings: [CorrectionFinding] { findings("please open codec today", "please open codex today") }
    private var traceFindings: [CorrectionFinding] {
        findings("we ordered from velvet tray last night", "we ordered from velvet trace last night")
    }

    private func active(_ mishearing: String, _ canonical: String, observations: Int = 1, at date: Date? = nil) -> LearnedCorrections.Entry {
        .init(mishearing: mishearing, canonical: canonical, observations: observations, isActive: true,
              firstObserved: date ?? start, lastObserved: date ?? start)
    }

    // MARK: Confirmation

    func testPlainCorrectionIsAppliedAfterOneObservation() {
        var learned = LearnedCorrections()
        let summary = learned.record(
            codecFindings, confirmationsRequired: 1, applicationName: "Slack",
            applicationBundleIdentifier: "com.tinyspeck.slackmacgap", at: start)
        XCTAssertEqual(summary, .init(activated: 1))
        XCTAssertEqual(learned.corrections, [.init(
            mishearing: "codec", canonical: "codex", observations: 1, isActive: true, evidence: .soundsAlike,
            needsExtraConfirmation: false, applicationName: "Slack", applicationBundleIdentifier: "com.tinyspeck.slackmacgap",
            firstObserved: start, lastObserved: start)])
        XCTAssertEqual(learned.activeVocabulary.apply(to: "then open codec again"), "then open codex again")
    }

    func testOrdinaryWordsNeedOneMoreObservation() {
        var learned = LearnedCorrections()
        XCTAssertEqual(learned.record(traceFindings, confirmationsRequired: 1, at: start), .init(proposed: 1))
        XCTAssertEqual(learned.corrections.map(\.isActive), [false])
        XCTAssertTrue(learned.activeVocabulary.corrections.isEmpty)
        XCTAssertEqual(learned.activeVocabulary.apply(to: "velvet tray"), "velvet tray")

        XCTAssertEqual(learned.record(traceFindings, confirmationsRequired: 1, at: start + day), .init(activated: 1))
        XCTAssertEqual(learned.corrections.map(\.observations), [2])
        XCTAssertEqual(learned.corrections.map(\.firstObserved), [start])
        XCTAssertEqual(learned.corrections.map(\.lastObserved), [start + day])
        XCTAssertEqual(learned.activeVocabulary.apply(to: "from velvet tray again"), "from velvet trace again")
        // The rule is tied to its neighbor and leaves the bare word alone.
        XCTAssertEqual(learned.activeVocabulary.apply(to: "the tray left"), "the tray left")
    }

    func testThresholdAddsToBothTiers() {
        var plain = LearnedCorrections(), ordinary = LearnedCorrections()
        XCTAssertEqual(plain.record(codecFindings, confirmationsRequired: 3, at: start), .init(proposed: 1))
        XCTAssertEqual(plain.record(codecFindings, confirmationsRequired: 3, at: start), .init(proposed: 1))
        XCTAssertEqual(plain.record(codecFindings, confirmationsRequired: 3, at: start), .init(activated: 1))
        for _ in 0..<3 { XCTAssertEqual(ordinary.record(traceFindings, confirmationsRequired: 3, at: start), .init(proposed: 1)) }
        XCTAssertEqual(ordinary.record(traceFindings, confirmationsRequired: 3, at: start), .init(activated: 1))
        XCTAssertEqual(ordinary.corrections[0].confirmationsRequired(threshold: 3), 4)
        XCTAssertEqual(plain.corrections[0].confirmationsRequired(threshold: 0), 1)
    }

    func testLoweringTheThresholdAppliesAProposalOnItsNextObservation() {
        var learned = LearnedCorrections()
        XCTAssertEqual(learned.record(codecFindings, confirmationsRequired: 3, at: start), .init(proposed: 1))
        XCTAssertEqual(learned.record(codecFindings, confirmationsRequired: 1, at: start), .init(activated: 1))
    }

    func testRejectedFindingsAreNotRecorded() {
        var learned = LearnedCorrections()
        for (before, after) in [("we can ship today", "we can't ship today"), ("invite 15 people today", "invite 50 people today"),
                                ("keep the online server list", "keep the offline server list"), ("we should meet tomorrow", "we should talk tomorrow"),
                                ("open the menu", "open the menu"), ("I really really like it", "I really like it")] {
            XCTAssertEqual(learned.record(findings(before, after), confirmationsRequired: 1, at: start), .init(), before)
        }
        XCTAssertTrue(learned.corrections.isEmpty)
    }

    // MARK: Duplicates

    func testPairCountsOncePerEdit() {
        var learned = LearnedCorrections()
        let twice = findings("open codec then close codec please", "open codex then close codex please")
        XCTAssertEqual(twice.compactMap(\.candidate).count, 2)
        XCTAssertEqual(learned.record(twice, confirmationsRequired: 1, at: start), .init(activated: 1))
        XCTAssertEqual(learned.corrections.map(\.observations), [1])
    }

    func testSamePairInOtherCapitalsAndSpacingIsOneEntry() {
        var learned = LearnedCorrections()
        _ = learned.record(codecFindings, confirmationsRequired: 3, at: start)
        _ = learned.record(findings("then run CODEC again", "then run Codex again"), confirmationsRequired: 3, at: start + day)
        XCTAssertEqual(learned.corrections.count, 1)
        XCTAssertEqual(learned.corrections[0].observations, 2)
        XCTAssertEqual(learned.corrections[0].canonical, "Codex", "the latest reliable capitals win")
        XCTAssertEqual(Set(learned.corrections.map(\.id)).count, 1)
    }

    func testAppliedPairObservedAgainOnlyCounts() {
        var learned = LearnedCorrections()
        _ = learned.record(codecFindings, confirmationsRequired: 1, applicationName: "Slack", at: start)
        XCTAssertEqual(learned.record(codecFindings, confirmationsRequired: 1, applicationName: "Notes", at: start + day), .init())
        XCTAssertEqual(learned.corrections.map(\.observations), [2])
        XCTAssertEqual(learned.corrections.map(\.applicationName), ["Notes"])
    }

    func testCapitalsOnlyRespellingIsConfirmedByItsRepeat() {
        var learned = LearnedCorrections()
        let respelling = findings("ask openai about it", "ask OpenAI about it")
        XCTAssertEqual(learned.record(respelling, confirmationsRequired: 2, at: start), .init(proposed: 1))
        XCTAssertEqual(learned.record(respelling, confirmationsRequired: 2, at: start), .init(activated: 1))
        XCTAssertEqual(learned.record(respelling, confirmationsRequired: 2, at: start), .init())
        XCTAssertEqual(learned.corrections.map(\.observations), [3])
        XCTAssertEqual(learned.activeVocabulary.apply(to: "ask openai and Openai"), "ask OpenAI and OpenAI")
        // Lowering the capitals again is the reverse edit.
        XCTAssertEqual(learned.record(findings("ask OpenAI about it", "ask openai about it"), confirmationsRequired: 2, at: start),
                       .init(retired: 1))
    }

    func testSentenceInitialCapitalIsReplacedByALaterReliableSpelling() {
        var learned = LearnedCorrections()
        XCTAssertEqual(learned.record(findings("Tray store is open.", "Trace store is open."), confirmationsRequired: 1, at: start),
                       .init(proposed: 1))
        XCTAssertEqual(learned.corrections.map(\.canonical), ["trace store"])
        XCTAssertEqual(learned.record(findings("visit the tray store today", "visit the Trace Store today"), confirmationsRequired: 1, at: start),
                       .init(activated: 1))
        XCTAssertEqual(learned.corrections.map(\.canonical), ["Trace Store"])
    }

    // MARK: Kept text

    func testProposalIsDroppedWhenTheUserLeavesItsMishearingStanding() {
        var learned = LearnedCorrections()
        let edit = findings("we ordered from velvet tray last night", "we ordered from velvet trace last night")
        XCTAssertEqual(learned.record(edit, keptText: "we ordered from velvet trace last night", confirmationsRequired: 1, at: start),
                       .init(proposed: 1))
        // Other words, and the words apart from each other, leave it alone.
        XCTAssertEqual(learned.record([], keptText: "the tray went to the velvet coast", confirmationsRequired: 1, at: start), .init())
        XCTAssertEqual(learned.record([], keptText: "velvet trayful", confirmationsRequired: 1, at: start), .init())
        XCTAssertEqual(learned.corrections.count, 1)
        // Capitals and punctuation around the words do not hide them.
        XCTAssertEqual(learned.record([], keptText: "The \"Velvet Tray\", again.", confirmationsRequired: 1, at: start), .init(declined: 1))
        XCTAssertTrue(learned.corrections.isEmpty)
    }

    func testKeptTextNeverDropsAnAppliedCorrectionOrThePairJustCorrected() {
        var learned = LearnedCorrections(corrections: [active("codec", "codex")])
        XCTAssertEqual(learned.record([], keptText: "open codec today", confirmationsRequired: 1, at: start), .init())
        XCTAssertEqual(learned.corrections.map(\.isActive), [true])
        // The user fixed one "velvet tray" and left a second one in the same dictation. The fix still counts once.
        let edit = findings("velvet tray and velvet tray again", "velvet trace and velvet tray again")
        XCTAssertEqual(learned.record(edit, keptText: "velvet trace and velvet tray again", confirmationsRequired: 1, at: start),
                       .init(proposed: 1))
        XCTAssertEqual(learned.corrections.map(\.mishearing), ["codec", "velvet tray"])
    }

    func testProposalConfirmedBeforeItsMishearingIsKeptIsApplied() {
        var learned = LearnedCorrections()
        let edit = findings("we ordered from velvet tray last night", "we ordered from velvet trace last night")
        _ = learned.record(edit, keptText: "we ordered from velvet trace last night", confirmationsRequired: 1, at: start)
        XCTAssertEqual(learned.record(edit, keptText: "we ordered from velvet trace last night", confirmationsRequired: 1, at: start),
                       .init(activated: 1))
    }

    // MARK: Undoing

    func testRevertingAnAppliedCorrectionRetiresIt() {
        var learned = LearnedCorrections(corrections: [active("codec", "codex"), active("cloud code", "Claude Code")])
        let summary = learned.record(findings("please open codex today", "please open codec today"), confirmationsRequired: 1, at: start)
        XCTAssertEqual(summary, .init(retired: 1))
        XCTAssertEqual(learned.corrections.map(\.mishearing), ["cloud code"], "and the reverse is not learned")
    }

    func testRevertingAnAnchoredCorrectionRetiresIt() {
        var preceding = LearnedCorrections(corrections: [active("velvet tray", "velvet trace")])
        XCTAssertEqual(preceding.record(
            findings("the velvet trace was caught", "the velvet tray was caught"), confirmationsRequired: 1, at: start), .init(retired: 1))
        XCTAssertTrue(preceding.corrections.isEmpty)

        var following = LearnedCorrections(corrections: [active("tray store", "trace store")])
        XCTAssertEqual(following.record(
            findings("visit the trace store today", "visit the tray store today"), confirmationsRequired: 1, at: start), .init(retired: 1))
        XCTAssertTrue(following.corrections.isEmpty)
    }

    func testRevertingIsRecognizedEvenWhenTheReverseWouldBeRefused() {
        // "the" beside it is no anchor, so the reverse edit is not a candidate. It still undoes the rule.
        var learned = LearnedCorrections(corrections: [active("tray", "trace")])
        let reverse = findings("it is the trace for them", "it is the tray for them")
        XCTAssertTrue(reverse.compactMap(\.candidate).isEmpty)
        XCTAssertEqual(learned.record(reverse, confirmationsRequired: 1, at: start), .init(retired: 1))
    }

    func testProposalIsNotRetiredByItsReverse() {
        var learned = LearnedCorrections()
        _ = learned.record(codecFindings, confirmationsRequired: 2, at: start)
        let summary = learned.record(findings("please open codex today", "please open codec today"), confirmationsRequired: 2, at: start)
        XCTAssertEqual(summary.retired, 0)
        XCTAssertTrue(learned.corrections.contains { $0.mishearing == "codec" && !$0.isActive })
    }

    func testRemove() {
        var learned = LearnedCorrections(corrections: [active("codec", "codex"), active("cloud code", "Claude Code")])
        learned.remove([learned.corrections[0].id, "missing"])
        XCTAssertEqual(learned.corrections.map(\.mishearing), ["cloud code"])
    }

    // MARK: Conflicts

    func testVocabularyWrittenByHandIsNeverContradicted() {
        let covered = VocabularyCorrections(corrections: [.init(canonical: "Codex", mishearings: ["codec"])])
        let wanted = VocabularyCorrections(corrections: [.init(canonical: "codec", mishearings: ["kodak"])])
        let rewritten = VocabularyCorrections(corrections: [.init(canonical: "Codex CLI", mishearings: ["codex"])])
        for vocabulary in [covered, wanted, rewritten] {
            var learned = LearnedCorrections()
            XCTAssertEqual(learned.record(codecFindings, confirmationsRequired: 1, vocabulary: vocabulary, at: start), .init())
            XCTAssertTrue(learned.corrections.isEmpty)
        }
    }

    func testAppliedCorrectionsAreNeverChained() {
        var learned = LearnedCorrections(corrections: [active("kodak", "Kodex")])
        // Would rewrite the result of the applied rule.
        XCTAssertEqual(learned.record(findings("please open Kodex today", "please open Kodiak today"), confirmationsRequired: 1, at: start), .init())
        // Would produce the mishearing of the applied rule.
        XCTAssertEqual(learned.record(findings("please open Kodiak today", "please open kodak today"), confirmationsRequired: 1, at: start), .init())
        XCTAssertEqual(learned.corrections.count, 1)
    }

    func testSecondSpellingForAnAppliedMishearingWaits() {
        var learned = LearnedCorrections(corrections: [active("codec", "codex")])
        let rival = findings("please open codec today", "please open Kodex today")
        XCTAssertEqual(learned.record(rival, confirmationsRequired: 1, at: start), .init(proposed: 1))
        XCTAssertEqual(learned.record(rival, confirmationsRequired: 1, at: start), .init(proposed: 1))
        XCTAssertEqual(learned.activeVocabulary.apply(to: "open codec"), "open codex")

        learned.remove([learned.corrections[0].id])
        XCTAssertEqual(learned.record(rival, confirmationsRequired: 1, at: start), .init(activated: 1))
        XCTAssertEqual(learned.activeVocabulary.apply(to: "open codec"), "open Kodex")
    }

    // MARK: Limits

    func testUnconfirmedProposalExpires() {
        var learned = LearnedCorrections()
        _ = learned.record(traceFindings, confirmationsRequired: 1, at: start)
        _ = learned.record(codecFindings, confirmationsRequired: 1, at: start)
        XCTAssertEqual(learned.record([], confirmationsRequired: 1, at: start + 30 * day), .init())
        XCTAssertEqual(learned.corrections.count, 2)
        _ = learned.record([], confirmationsRequired: 1, at: start + 31 * day)
        XCTAssertEqual(learned.corrections.map(\.mishearing), ["codec"], "applied entries stay")
        // After expiry the count starts over.
        XCTAssertEqual(learned.record(traceFindings, confirmationsRequired: 1, at: start + 32 * day), .init(proposed: 1))
    }

    func testOldestProposalsAreDroppedBeyondCapacityAndAppliedEntriesNever() {
        var entries = (0..<LearnedCorrections.capacity - 2).map { active("term\($0)", "Term \($0)") }
        entries += (0..<4).map {
            .init(mishearing: "proposal\($0)", canonical: "Proposal \($0)", firstObserved: start, lastObserved: start + Double($0) * day)
        }
        var learned = LearnedCorrections(corrections: entries)
        XCTAssertEqual(learned.record(codecFindings, confirmationsRequired: 1, at: start + 5 * day), .init(activated: 1))
        XCTAssertEqual(learned.corrections.count, LearnedCorrections.capacity)
        XCTAssertEqual(learned.corrections.filter { !$0.isActive }.map(\.mishearing), ["proposal3"])
        XCTAssertTrue(learned.corrections.contains { $0.mishearing == "codec" && $0.isActive })

        var full = LearnedCorrections(corrections: (0..<LearnedCorrections.capacity + 5).map { active("term\($0)", "Term \($0)") })
        _ = full.record(codecFindings, confirmationsRequired: 1, at: start)
        XCTAssertEqual(full.corrections.count, LearnedCorrections.capacity + 6)
    }

    // MARK: Use

    func testOnlyAppliedEntriesReachTheVocabularyInLearningOrder() {
        let learned = LearnedCorrections(corrections: [
            active("codec", "codex"), .init(mishearing: "kodak", canonical: "Kodex"), active("codecs", "codex"),
            active("cloud code", "Claude Code"),
        ])
        XCTAssertEqual(learned.activeVocabulary, VocabularyCorrections(corrections: [
            .init(canonical: "codex", mishearings: ["codec", "codecs"]), .init(canonical: "Claude Code", mishearings: ["cloud code"]),
        ]))
    }

    func testVocabularyWrittenByHandWinsWhenMerged() {
        let manual = VocabularyCorrections(corrections: [
            .init(canonical: "Codex", mishearings: ["codec"]), .init(canonical: "worktree", mishearings: ["work tree"]),
            .init(canonical: "Kestrel CLI", mishearings: ["kestrel"]),
        ])
        let learned = LearnedCorrections(corrections: [
            active("codec", "Kodex"),          // the mishearing is taken
            active("worktree", "work-tree"),   // the mishearing is a spelling the user wrote
            active("castrol", "Kestrel"),      // the spelling would be rewritten again
            active("super base", "Supabase"),
        ]).activeVocabulary
        let merged = manual.merging(learned)
        XCTAssertEqual(merged.corrections.dropFirst(3), [.init(canonical: "Supabase", mishearings: ["super base"])])
        XCTAssertEqual(merged.apply(to: "open codec in the worktree with castrol and super base"),
                       "open Codex in the worktree with castrol and Supabase")
        XCTAssertEqual(manual.merging(.init()), manual)
    }

    func testBoostingTermsAreAppliedSpellingsMostObservedFirst() {
        let learned = LearnedCorrections(corrections: [
            active("codec", "codex", observations: 2), active("kodak", "Codex", observations: 5, at: start),
            active("super base", "Supabase", observations: 5, at: start + day), .init(mishearing: "ex why zee", canonical: "XYZ", observations: 9),
        ])
        XCTAssertEqual(learned.boostingTerms, ["Supabase", "Codex"])
    }

    // MARK: File

    private func temporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("learned-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("learned-corrections.json")
    }

    func testRoundTripKeepsEveryField() throws {
        var learned = LearnedCorrections()
        _ = learned.record(codecFindings, confirmationsRequired: 1, applicationName: "Slack",
                           applicationBundleIdentifier: "com.tinyspeck.slackmacgap", at: start)
        _ = learned.record(traceFindings, confirmationsRequired: 1, at: start + day)
        let file = try temporaryFile()
        try learned.save(to: file)
        XCTAssertEqual(try LearnedCorrections.load(from: file), learned)

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        let first = try XCTUnwrap((object["corrections"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(first.keys), [
            "mishearing", "canonical", "observations", "isActive", "evidence", "needsExtraConfirmation", "applicationName",
            "applicationBundleIdentifier", "firstObserved", "lastObserved",
        ])
        XCTAssertEqual(first["evidence"] as? String, "soundsAlike")
        XCTAssertEqual(first["lastObserved"] as? String, "2027-01-15T08:00:00Z")
    }

    func testFileFromALaterVersionIsRefused() throws {
        let file = try temporaryFile()
        try Data(#"{"version": 2, "corrections": []}"#.utf8).write(to: file)
        XCTAssertThrowsError(try LearnedCorrections.load(from: file))
        try Data(#"{"version": 1, "corrections": []}"#.utf8).write(to: file)
        XCTAssertEqual(try LearnedCorrections.load(from: file), LearnedCorrections())
        try Data(#"{"corrections": []}"#.utf8).write(to: file)
        XCTAssertThrowsError(try LearnedCorrections.load(from: file))
    }
}
