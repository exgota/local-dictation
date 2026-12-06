import XCTest

@testable import TextProcessing

/// A fixed dictionary, so the tests do not depend on the word list of the Mac that runs them.
let correctionTestLexicon = WordLexicon(words: [
    "velvet", "tray", "trace", "codex", "cloud", "code", "work", "tree", "plan", "plot", "send", "sent", "meet", "talk",
    "great", "good", "store", "menu", "open", "use", "model", "please", "today", "ordered", "night", "last", "run",
    "running", "test", "report", "review", "people", "items", "box", "working", "server", "list", "file", "check",
    "affect", "effect", "super", "base", "ask", "git", "hub", "mail", "dev", "branch", "new", "build", "ship", "launch",
    "tomorrow", "team", "pizza", "pasta", "order", "lambda", "online", "offline", "internal", "external", "include", "exclude", "enable",
    "disable", "able", "unable", "increase", "decrease", "useful", "useless", "sync", "async", "price", "prize",
])

final class CorrectionExtractorTests: XCTestCase {
    private func findings(_ before: String, _ after: String) -> [CorrectionFinding] {
        CorrectionExtractor.findings(before: before, after: after, lexicon: correctionTestLexicon)
    }

    private func candidates(_ before: String, _ after: String) -> [CorrectionCandidate] {
        findings(before, after).compactMap(\.candidate)
    }

    private func rejections(_ before: String, _ after: String) -> [CorrectionRejection] {
        findings(before, after).compactMap { finding in
            if case .failure(let rejection) = finding.assessment { return rejection }
            return nil
        }
    }

    private func pairs(_ before: String, _ after: String) -> [[String]] {
        candidates(before, after).map { [$0.mishearing, $0.canonical] }
    }

    // MARK: What is learned

    func testOrdinaryWordIsLearnedWithTheWordBesideIt() {
        let learned = candidates("we ordered from velvet tray last night", "we ordered from velvet trace last night")
        XCTAssertEqual(learned, [CorrectionCandidate(
            mishearing: "velvet tray", canonical: "velvet trace", evidence: .soundsAlike, needsExtraConfirmation: true)])
    }

    func testCapitalizedNameIsLearnedAtOnce() {
        let learned = candidates("we ordered from velvet tray last night", "we ordered from Velvet Trace last night")
        XCTAssertEqual(learned, [CorrectionCandidate(mishearing: "velvet tray", canonical: "Velvet Trace", evidence: .soundsAlike)])
    }

    func testTermOutsideTheDictionaryIsLearnedAlone() {
        XCTAssertEqual(candidates("please open codec and run it", "please open codex and run it"),
                       [CorrectionCandidate(mishearing: "codec", canonical: "codex", evidence: .soundsAlike)])
    }

    func testAcronymBecomesPhrase() {
        XCTAssertEqual(candidates("ship it to the DVB today", "ship it to the dev VM today"),
                       [CorrectionCandidate(mishearing: "DVB", canonical: "dev VM", evidence: .soundsAlike)])
    }

    func testPhraseBecomesName() {
        XCTAssertEqual(pairs("ask cloud code to review it", "ask Claude Code to review it"), [["cloud code", "Claude Code"]])
        XCTAssertEqual(pairs("store it in super base today", "store it in Supabase today"), [["super base", "Supabase"]])
    }

    func testRespellingKeepsLettersAndChangesSpacingOrCapitals() {
        XCTAssertEqual(candidates("make a new work tree for it", "make a new worktree for it"),
                       [CorrectionCandidate(mishearing: "work tree", canonical: "worktree", evidence: .respelling)])
        XCTAssertEqual(pairs("push it to git hub today", "push it to GitHub today"), [["git hub", "GitHub"]])
        XCTAssertEqual(pairs("ask openai about it", "ask OpenAI about it"), [["openai", "OpenAI"]])
        XCTAssertEqual(pairs("use gpt 5 for it", "use GPT-5 for it"), [["gpt 5", "GPT-5"]])
        XCTAssertEqual(pairs("edit claude md first", "edit CLAUDE.md first"), [["claude md", "CLAUDE.md"]])
    }

    func testTwoSeparateCorrectionsInOneDictation() {
        XCTAssertEqual(pairs("open codec then ask cloud code to review", "open codex then ask Claude Code to review"),
                       [["codec", "codex"], ["cloud code", "Claude Code"]])
    }

    func testUnrelatedSoundNeedsExtraConfirmation() {
        let learned = candidates("ask the lambda team about it", "ask the Kestrel team about it")
        XCTAssertEqual(learned.map(\.evidence), [.unrelatedSound])
        XCTAssertEqual(learned.map(\.needsExtraConfirmation), [true])
    }

    func testSurroundingPunctuationIsNotPartOfTheTerm() {
        XCTAssertEqual(pairs("Then open (codec), please.", "Then open (codex), please."), [["codec", "codex"]])
        XCTAssertEqual(pairs("please open \"codec\" today", "please open \"codex\" today"), [["codec", "codex"]])
    }

    func testOrdinaryWordAnchorsToTheFollowingWordWhenThePrecedingOneIsAFunctionWord() {
        XCTAssertEqual(pairs("visit the tray store today", "visit the trace store today"), [["tray store", "trace store"]])
    }

    func testSentenceInitialCapitalIsNotLearnedForADictionaryWord() {
        let learned = candidates("Tray store is open.", "Trace store is open.")
        XCTAssertEqual(learned.map(\.mishearing), ["tray store"])
        XCTAssertEqual(learned.map(\.canonical), ["trace store"])
        XCTAssertEqual(learned.map(\.hasReliableCapitalization), [false])
    }

    func testSentenceInitialNameKeepsItsCapital() {
        XCTAssertEqual(pairs("Done. Cloud code is ready", "Done. Claude Code is ready"), [["cloud code", "Claude Code"]])
        XCTAssertEqual(pairs("it works. Kodak is next", "it works. Kodex is next"), [["Kodak", "Kodex"]])
    }

    func testAnchorNeverCrossesAClauseBoundary() {
        // "great," ends its clause and "the" is a function word, so "tray" has nothing to hold on to.
        XCTAssertEqual(rejections("that was great, tray the menu", "that was great, trace the menu"), [.unanchoredOrdinaryWord])
    }

    // MARK: What is refused

    func testPureDeletionAndPureInsertionLearnNothing() {
        XCTAssertTrue(findings("I really really like the menu", "I really like the menu").isEmpty)
        XCTAssertTrue(findings("open the menu", "open the new menu today").isEmpty)
        XCTAssertTrue(findings("open the menu", "open the menu and then keep typing for a long while after").isEmpty)
    }

    func testIdenticalTextAndPunctuationTweaksLearnNothing() {
        XCTAssertTrue(findings("open the menu", "open the menu").isEmpty)
        XCTAssertTrue(findings("open the menu please", "open the menu, please.").isEmpty)
        XCTAssertEqual(rejections("well lets open it", "well let's open it"), [.punctuationOnly])
    }

    func testLargeRewriteLearnsNothing() {
        XCTAssertTrue(findings("open codec and run the report for the team today",
                               "launch codex then build a list for my people tomorrow").isEmpty)
        // One phrase of four words replaced.
        XCTAssertTrue(candidates("please send the long status report to the team", "please ship our new build to the team").isEmpty)
    }

    func testWholeFieldReplacedLearnsNothing() {
        XCTAssertEqual(rejections("codec", "codex"), [.noContext])
        XCTAssertEqual(rejections("hello world", "Message #general"), [.noContext])
    }

    func testFunctionWordsAreNeverLearned() {
        XCTAssertEqual(rejections("put it in the box", "put it on the box"), [.functionWord])
        XCTAssertEqual(rejections("open codec today", "open the today"), [.functionWord])
        XCTAssertEqual(rejections("look into it", "look in to it"), [.functionWord])
    }

    func testNumbersAndMoneyNeverChange() {
        XCTAssertEqual(rejections("invite fifteen people today", "invite fifty people today"), [.quantity])
        XCTAssertEqual(rejections("invite 15 people today", "invite 50 people today"), [.quantity])
        XCTAssertEqual(rejections("it costs $5 today", "it costs $50 today"), [.quantity])
        XCTAssertEqual(rejections("add to items today", "add two items today"), [.quantity])
        XCTAssertEqual(rejections("it grew 5% today", "it grew 5 today"), [.quantity])
        XCTAssertEqual(rejections("use gpt 5 for it", "use GPT-4 for it"), [.quantity])
    }

    func testDatesNeverChange() {
        XCTAssertEqual(rejections("meet on Monday please", "meet on Tuesday please"), [.date])
        XCTAssertEqual(rejections("ship it today please", "ship it tomorrow please"), [.date])
    }

    func testNegationNeverChanges() {
        XCTAssertEqual(rejections("we can ship today", "we can't ship today"), [.negation])
        XCTAssertEqual(rejections("we cant ship today", "we can ship today"), [.negation])
        XCTAssertEqual(rejections("the server is working", "the server isn’t working"), [.negation])
        XCTAssertEqual(rejections("it is now working", "it is not working"), [.negation])
    }

    func testOppositesNeverChange() {
        for (first, second) in [("online", "offline"), ("internal", "external"), ("include", "exclude"), ("enable", "disable"),
                                ("able", "unable"), ("increase", "decrease"), ("useful", "useless"), ("sync", "async"),
                                ("upload", "download"), ("encode", "decode"), ("login", "logout")] {
            XCTAssertEqual(rejections("keep the \(first) server list", "keep the \(second) server list"), [.antonym], "\(first) to \(second)")
            XCTAssertEqual(rejections("keep the \(second) server list", "keep the \(first) server list"), [.antonym], "\(second) to \(first)")
        }
    }

    func testGrammarEndingsAreNotMishearings() {
        XCTAssertEqual(rejections("run the test today", "run the tests today"), [.inflection])
        XCTAssertEqual(rejections("we review the report", "we reviewed the report"), [.inflection])
    }

    func testWordBeingDeletedIsNotACorrection() {
        XCTAssertEqual(rejections("please open codec today", "please open cod today"), [.truncation])
    }

    func testFirstLetterCaseAloneIsNotLearned() {
        XCTAssertEqual(rejections("ask claude about it", "ask Claude about it"), [.capitalizationOnly])
    }

    func testRewordingIsNotLearned() {
        XCTAssertEqual(rejections("we should meet tomorrow", "we should talk tomorrow"), [.rewording])
        XCTAssertEqual(rejections("that was great pizza", "that was good pizza"), [.rewording])
        XCTAssertEqual(rejections("open the store menu", "open the store list"), [.rewording])
    }

    func testSoundAlikeOrdinaryWordsNeedConfirmationAndAnAnchor() {
        let learned = candidates("please send the report", "please sent the report")
        XCTAssertEqual(learned, [CorrectionCandidate(
            mishearing: "please send", canonical: "please sent", evidence: .soundsAlike, needsExtraConfirmation: true)])
        // Consonants alone cannot tell "pizza" from "pasta", so the pair is held for confirmation and never applied
        // to the bare word.
        XCTAssertEqual(candidates("we order pizza for the team", "we order pasta for the team"), [CorrectionCandidate(
            mishearing: "order pizza", canonical: "order pasta", evidence: .soundsAlike, needsExtraConfirmation: true)])
        XCTAssertEqual(rejections("it is the pizza for them", "it is the pasta for them"), [.unanchoredOrdinaryWord])
    }

    func testAddressesAndPathsAreNotLearned() {
        XCTAssertEqual(rejections("open docs/read me today", "open docs/README today"), [.identifier])
        XCTAssertEqual(rejections("mail sam@example.com today", "mail pam@example.com today"), [.identifier])
    }

    func testVeryShortAndLopsidedReplacementsAreNotLearned() {
        XCTAssertEqual(rejections("open x today", "open y today"), [.tooShort])
        XCTAssertEqual(rejections("open Kodak today", "open Konfigurationsdatei today"), [.disproportionate])
    }

    func testReplacementAcrossALineBreakIsNotLearned() {
        XCTAssertTrue(candidates("open cloud\ncode today", "open Claude\nCode today").isEmpty)
    }

    // MARK: Properties

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private static let vocabulary = [
        "open", "codec", "the", "velvet", "tray", "menu", "today", "please", "run", "report", "fifteen", "not", "online",
        "Claude", "cloud", "code", "server", "is", "working", "and", "send", "it", "to", "team", "Monday", "$5", "can't",
    ]

    private func sentence(_ generator: inout Generator, count: Int) -> [String] {
        (0..<count).map { _ in Self.vocabulary.randomElement(using: &generator)! }
    }

    func testRemovingOrAddingWordsNeverYieldsACandidate() {
        var generator = Generator(state: 7)
        for _ in 0..<300 {
            let words = sentence(&generator, count: Int.random(in: 2...14, using: &generator))
            let start = Int.random(in: 0..<words.count, using: &generator)
            let end = Int.random(in: start..<words.count, using: &generator)
            let shorter = Array(words[..<start] + words[(end + 1)...])
            let text = words.joined(separator: " "), removed = shorter.joined(separator: " ")
            XCTAssertTrue(candidates(text, removed).isEmpty, "\(text) -> \(removed)")
            XCTAssertTrue(candidates(removed, text).isEmpty, "\(removed) -> \(text)")
        }
    }

    func testEveryCandidateIsTextThatWasThereAndTextThatIsThere() {
        var generator = Generator(state: 11)
        var learned = 0
        for _ in 0..<600 {
            var words = sentence(&generator, count: Int.random(in: 3...12, using: &generator))
            let before = words.joined(separator: " ")
            for _ in 0..<Int.random(in: 1...2, using: &generator) {
                words[Int.random(in: 0..<words.count, using: &generator)] = Self.vocabulary.randomElement(using: &generator)!
            }
            let after = words.joined(separator: " ")
            for candidate in candidates(before, after) {
                learned += 1
                XCTAssertTrue((" " + before.lowercased() + " ").contains(" " + candidate.mishearing.lowercased() + " "), "\(before) -> \(after)")
                XCTAssertTrue((" " + after.lowercased() + " ").contains(" " + candidate.canonical.lowercased() + " "), "\(before) -> \(after)")
                XCTAssertLessThanOrEqual(candidate.mishearing.split(separator: " ").count, CorrectionExtractor.maximumWords + 1)
                // No guarded word may sit on one side only.
                for guarded in ["fifteen", "not", "Monday", "$5", "can't"] {
                    XCTAssertEqual(candidate.mishearing.contains(guarded), candidate.canonical.contains(guarded), "\(before) -> \(after)")
                }
            }
        }
        XCTAssertGreaterThan(learned, 0)
    }

    func testVerdictOnGuardedChangesHoldsInBothDirections() {
        let guarded: Set<CorrectionRejection> = [.quantity, .date, .negation, .antonym]
        var generator = Generator(state: 23)
        for _ in 0..<400 {
            let first = Self.vocabulary.randomElement(using: &generator)!, second = Self.vocabulary.randomElement(using: &generator)!
            let forward = rejections("please open \(first) server", "please open \(second) server")
            let backward = rejections("please open \(second) server", "please open \(first) server")
            XCTAssertEqual(forward.contains(where: guarded.contains), backward.contains(where: guarded.contains), "\(first) and \(second)")
        }
    }

    // MARK: Parts

    func testWordsCarryClauseAndSentenceBoundaries() {
        let words = CorrectionExtractor.words(in: "Open it. Then, wait\nfor $5 (maybe)…done", beginsField: true)
        XCTAssertEqual(words.map(\.text), ["Open", "it", "Then", "wait", "for", "$5", "maybe", "done"])
        XCTAssertEqual(words.map(\.followsBreak), [false, false, true, true, true, false, true, true])
        XCTAssertEqual(words.map(\.beginsSentence), [true, false, true, false, true, false, false, true])
    }

    func testSoundsAlike() {
        for (first, second) in [("tray", "trace"), ("codec", "codex"), ("DVB", "dev VM"), ("cloud code", "Claude Code"),
                                ("jason", "JSON"), ("sequel", "SQL"), ("engine x", "nginx"), ("super base", "Supabase")] {
            XCTAssertTrue(PhoneticSimilarity.soundsAlike(first, second), "\(first) and \(second)")
        }
        for (first, second) in [("meet", "talk"), ("great", "good"), ("menu", "list"), ("hello", "hi"), ("big", "large")] {
            XCTAssertFalse(PhoneticSimilarity.soundsAlike(first, second), "\(first) and \(second)")
        }
    }

    func testLexiconTreatsInflectionsAsOrdinaryAndNamesAsNot() {
        XCTAssertTrue(correctionTestLexicon.isOrdinaryWord("stores"))
        XCTAssertTrue(correctionTestLexicon.isOrdinaryWord("used"))
        XCTAssertTrue(correctionTestLexicon.isOrdinaryWord("the"))
        XCTAssertFalse(correctionTestLexicon.isOrdinaryWord("codec"))
        XCTAssertFalse(correctionTestLexicon.isOrdinaryWord("Store"))
        XCTAssertFalse(correctionTestLexicon.isOrdinaryWord("gpt-5"))
    }

    func testSystemWordListAnswersWithoutLoadingTheFile() {
        // The list is part of macOS. Should it be missing, every word counts as ordinary, which this also satisfies.
        XCTAssertTrue(WordLexicon.system.isOrdinaryWord("trace"))
        XCTAssertFalse(WordLexicon.system.isOrdinaryWord("Trace"))
    }
}
