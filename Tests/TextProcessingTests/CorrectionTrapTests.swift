import XCTest

@testable import TextProcessing

/// Edits a person makes to dictated text that are not corrections of a mishearing. None of them may ever become a
/// rule, whichever dictionary answers. The suite runs every trap against the system word list alone and against the
/// system spell checker, and prints what it counted.
@MainActor final class CorrectionTrapTests: XCTestCase {
    /// Edits from which nothing at all may be proposed.
    private static let traps: [(category: String, edits: [(before: String, after: String)])] = [
        ("rewording", [
            ("I am happy with the results", "I am pleased with the results"),
            ("we should start the meeting now", "we should begin the meeting now"),
            ("the build is quick on this machine", "the build is fast on this machine"),
            ("send me the document later", "send me the file later"),
            ("that was a big mistake", "that was a huge mistake"),
            ("I think this works", "I believe this works"),
            ("the customer wants a refund", "the client wants a refund"),
            ("please review the proposal", "please read the proposal"),
            ("it looks great to me", "it looks good to me"),
            ("we will talk about the budget", "we will discuss the budget"),
            ("the report is almost done", "the report is nearly finished"),
            ("thanks for the help", "thanks for the support"),
            ("their house is big", "there house is big"),
            ("I want to buy a car", "I want to rent a car"),
            ("the weather is nice", "the weather is lovely"),
            ("the --force flag is risky", "the --verbose flag is risky"),
        ]),
        ("deletion", [
            ("I really think we should go", "I think we should go"),
            ("send it tomorrow morning", "send it"),
            ("First point. Second point.", "First point."),
            ("so um we can start", "so we can start"),
            ("please open codec today", ""),
            ("please open codec today", "open"),
            ("we can ship the build today", "today we can ship the build"),
            ("call Toshiva about the laptop", "call about the laptop"),
            ("the quick brown fox jumps over the lazy dog", "the fox jumps"),
            ("hello there, general Kenobi", "hello there"),
        ]),
        ("partial backspace", [
            ("please open codec today", "please open cod today"),
            ("please open codec today", "please open today"),
            ("meeting with Toshiba", "meeting with Tosh"),
            ("meeting with Toshiba tomorrow", "meeting with T tomorrow"),
            ("send the quarterly report", "send the quarter report"),
            ("send the quarterly report", "send the quarterly rep"),
            ("we reviewed the documentation", "we reviewed the doc"),
            ("we reviewed the documentation", "we reviewed the"),
            ("ask Supabase support", "ask Supa support"),
            ("the Kubernetes cluster is down", "the Kube cluster is down"),
            ("please open codec today", "please open c"),
            ("please open codec today", "please op"),
        ]),
        ("number or date", [
            ("the meeting is at 3 pm", "the meeting is at 4 pm"),
            ("we need 15 units", "we need 50 units"),
            ("we need fifteen units", "we need fifty units"),
            ("it costs $20 a month", "it costs $25 a month"),
            ("growth was 5 percent", "growth was 15 percent"),
            ("call me on Tuesday", "call me on Thursday"),
            ("it is due in March", "it is due in May"),
            ("version two is ready", "version three is ready"),
            ("take the first option", "take the second option"),
            ("in 2024 we grew", "in 2025 we grew"),
            ("see you at 9:30 tomorrow", "see you at 10:30 tomorrow"),
            ("ship it today", "ship it tomorrow"),
            ("a dozen eggs", "a hundred eggs"),
            ("twenty people came", "20 people came"),
            ("use port 8080 for now", "use port 8081 for now"),
            ("release 1.2 is out", "release 1.3 is out"),
            ("the morning standup", "the afternoon standup"),
            ("pay the invoice monthly", "pay the invoice weekly"),
            ("a 10% discount", "a 20% discount"),
            ("we have two servers", "we have too servers"),
        ]),
        ("negation or opposite", [
            ("we can ship today", "we can't ship today"),
            ("this is not ready", "this is now ready"),
            ("do include the logs", "do exclude the logs"),
            ("turn the feature on", "turn the feature off"),
            ("enable the flag first", "disable the flag first"),
            ("the test passed", "the test failed"),
            ("I agree with that", "I disagree with that"),
            ("prices will increase", "prices will decrease"),
            ("it is possible", "it is impossible"),
            ("the server is online", "the server is offline"),
            ("accept the request", "reject the request"),
            ("before the meeting", "after the meeting"),
            ("he said yes", "she said yes"),
            ("I do want that", "I don't want that"),
            ("that is valid input", "that is invalid input"),
            ("upload the file", "download the file"),
            ("the door was locked", "the door was unlocked"),
            ("always run the migration", "never run the migration"),
            ("it was a success", "it was a failure"),
            ("that is legal here", "that is illegal here"),
        ]),
        ("address, path or handle", [
            ("email bob@example.com today", "email rob@example.com today"),
            ("open src/main.swift now", "open src/app.swift now"),
            ("go to example.com/docs for more", "go to example.org/docs for more"),
            ("visit github.com today", "visit gitlab.com today"),
            ("the file is at ~/Documents/notes.txt", "the file is at ~/Desktop/notes.txt"),
            ("ping @alice about it", "ping @alicia about it"),
            ("set API_KEY in the environment", "set API_TOKEN in the environment"),
            ("edit main.swift first", "edit app.swift first"),
            ("see https://example.com/a", "see https://example.com/b"),
            ("run it on staging.example.com", "run it on preview.example.com"),
            ("C:\\Users\\bob is the folder", "C:\\Users\\rob is the folder"),
            ("import user_name here", "import user_id here"),
        ]),
    ]

    /// Sound-alike everyday words. A second observation may confirm them, one never applies them.
    private static let homophones: [(before: String, after: String)] = [
        ("we need to affect change here", "we need to effect change here"),
        ("the price money was large", "the prize money was large"),
        ("we ordered from velvet tray last night", "we ordered from velvet trace last night"),
        ("send it by email today", "send it by Gmail today"),
        ("the Gmail thread is long", "the email thread is long"),
        ("please open codec and run it", "please open codex and run it"),
    ]

    /// Real corrections, so that a suite of refusals cannot pass by refusing everything.
    private static let corrections: [(before: String, after: String, mishearing: String, canonical: String)] = [
        ("meeting with Toshiva tomorrow", "meeting with Toshiba tomorrow", "Toshiva", "Toshiba"),
        ("ask Vorel about the invoice", "ask Vorrel about the invoice", "Vorel", "Vorrel"),
        ("deploy to super base tonight", "deploy to Supabase tonight", "super base", "Supabase"),
        ("push it to git hub today", "push it to GitHub today", "git hub", "GitHub"),
        ("we use data dog for metrics", "we use Datadog for metrics", "data dog", "Datadog"),
        ("call the A P I again", "call the API again", "A P I", "API"),
        ("we run it on node js", "we run it on Node.js", "node js", "Node.js"),
        ("ask kodex to fix it", "ask Codex to fix it", "kodex", "Codex"),
    ]

    private var lexicons: [(name: String, lexicon: WordLexicon)] {
        [("system word list", .system), ("spell checker", .spellChecked)]
    }

    func testNoTrapIsEverProposed() {
        var report: [String] = []
        for (name, lexicon) in lexicons {
            for (category, edits) in Self.traps {
                var refused = 0
                for edit in edits {
                    let candidates = CorrectionExtractor.findings(before: edit.before, after: edit.after, lexicon: lexicon).compactMap(\.candidate)
                    XCTAssertEqual(candidates, [], "\(category), \(name): \(edit.before) => \(edit.after)")
                    if candidates.isEmpty { refused += 1 }
                    // Seen as the middle of a longer field, the verdict is the same.
                    let inField = CorrectionExtractor.findings(
                        before: "Notes so far. " + edit.before + " More notes.", after: "Notes so far. " + edit.after + " More notes.",
                        lexicon: lexicon).compactMap(\.candidate)
                    XCTAssertEqual(inField, [], "\(category) inside a field, \(name): \(edit.before) => \(edit.after)")
                }
                report.append("\(name), \(category): \(refused) of \(edits.count) refused")
            }
        }
        print("correction traps\n" + report.joined(separator: "\n"))
    }

    func testSoundAlikeEverydayWordsAreNeverAppliedAfterOneObservation() {
        for (name, lexicon) in lexicons {
            for edit in Self.homophones {
                var learned = LearnedCorrections()
                let findings = CorrectionExtractor.findings(before: edit.before, after: edit.after, lexicon: lexicon)
                _ = learned.record(findings, keptText: edit.after, confirmationsRequired: 1)
                XCTAssertEqual(learned.corrections.filter(\.isActive).map(\.mishearing), [], "\(name): \(edit.before) => \(edit.after)")
                // Leaving the same words standing in the next dictation withdraws the proposal.
                _ = learned.record([], keptText: edit.before, confirmationsRequired: 1)
                XCTAssertEqual(learned.corrections.map(\.mishearing), [], "\(name): \(edit.before) kept")
            }
        }
    }

    func testRealCorrectionsAreStillLearned() {
        var applied = 0
        for edit in Self.corrections {
            for (name, lexicon) in lexicons {
                let candidates = CorrectionExtractor.findings(before: edit.before, after: edit.after, lexicon: lexicon).compactMap(\.candidate)
                XCTAssertEqual(candidates.map { [$0.mishearing, $0.canonical] }, [[edit.mishearing, edit.canonical]], name)
            }
            var learned = LearnedCorrections()
            let findings = CorrectionExtractor.findings(before: edit.before, after: edit.after, lexicon: .spellChecked)
            if learned.record(findings, keptText: edit.after, confirmationsRequired: 1).activated == 1 { applied += 1 }
        }
        print("correction traps\nspell checker, real corrections applied after one observation: \(applied) of \(Self.corrections.count)")
        XCTAssertGreaterThanOrEqual(applied, Self.corrections.count - 1)
    }

    // MARK: Timelines

    private enum Step {
        case key(TimeInterval)
        case commit(TimeInterval)
        case read(TimeInterval, String?)
        case readUnfocused(TimeInterval, String?)
        case dictate(TimeInterval, String?)
    }

    private let dictated = "please open codec today"

    /// Plays readings and key presses into an observation of `dictated` and returns what is learned from its conclusion.
    private func learned(from steps: [Step], lexicon: WordLexicon, file: StaticString = #filePath, line: UInt = #line) -> [LearnedCorrections.Entry] {
        var observation = CorrectionObservation(insertedText: dictated, startedAt: 0)!
        XCTAssertNil(observation.record(.init(value: dictated), at: 0.25), file: file, line: line)
        var conclusion: CorrectionObservation.Conclusion?
        for step in steps where conclusion == nil {
            switch step {
            case .key(let time): observation.keyPressed(isCommit: false, at: time)
            case .commit(let time): observation.keyPressed(isCommit: true, at: time)
            case .read(let time, let value): conclusion = observation.record(.init(value: value), at: time)
            case .readUnfocused(let time, let value): conclusion = observation.record(.init(isFocused: false, value: value), at: time)
            case .dictate(let time, let value): conclusion = observation.concludeForDictation(reading: value.map { .init(value: $0) }, at: time)
            }
        }
        guard let conclusion else {
            XCTFail("the timeline did not end the observation", file: file, line: line)
            return []
        }
        var learned = LearnedCorrections()
        let findings = conclusion.edit.map { CorrectionExtractor.findings(in: $0, lexicon: lexicon) } ?? []
        _ = learned.record(findings, keptText: conclusion.keptPassage, confirmationsRequired: 1)
        return learned.corrections
    }

    func testRapidAndUnfinishedEditsLearnNothing() {
        let timelines: [(name: String, steps: [Step])] = [
            ("dictating again while the word is half deleted", [
                .key(2), .key(2.1), .read(2.35, "please open cod today"), .key(2.5), .key(2.6), .dictate(2.65, "please open co today"),
            ]),
            ("dictating again before the last keys show", [
                .key(2), .read(2.25, "please open cod today"), .key(2.3), .key(2.4), .dictate(2.45, nil),
            ]),
            ("sending while the word is half typed", [
                .key(2), .read(2.25, "please open cod today"), .key(2.5), .key(2.6), .commit(2.65), .read(2.85, ""), .read(4, ""),
            ]),
            ("an edit that is taken back", [
                .key(2), .read(2.25, "please open codex today"), .read(4, "please open codex today"), .key(6),
                .read(6.25, dictated), .read(60, dictated),
            ]),
            ("a sentence typed after the dictation", [
                .key(2), .key(3), .read(3.25, dictated + " and then call me"), .read(60, dictated + " and then call me"),
            ]),
            ("a word typed into the middle", [
                .key(2), .read(2.25, "please open the codec today"), .read(60, "please open the codec today"),
            ]),
            ("the whole passage typed over", [
                .key(2), .key(4), .read(4.25, "never mind I will do it myself"), .read(60, "never mind I will do it myself"),
            ]),
            ("deleting backwards with a pause in the middle", [
                .key(2), .read(2.25, "please open cod"), .read(4, "please open cod"), .key(5), .read(5.25, "ple"), .read(6.5, "ple"),
            ]),
            ("everything deleted", [
                .key(2), .read(2.25, ""), .read(3.5, ""),
            ]),
            ("a long text pasted over the passage", [
                .key(2), .read(2.25, String(repeating: "pasted words ", count: 400)), .read(3.5, String(repeating: "pasted words ", count: 400)),
            ]),
            ("leaving the field in the middle of a word", [
                .key(2), .readUnfocused(2.25, "please open cod today"), .key(2.5), .readUnfocused(2.6, "please open co today"),
                .readUnfocused(7.5, "please open co today"),
            ]),
            ("the field stops answering after one key", [
                .key(2), .read(2.25, "please open code today"), .read(2.5, nil), .read(3.6, nil),
            ]),
        ]
        var refused = 0
        for (name, steps) in timelines {
            for (lexiconName, lexicon) in lexicons {
                let entries = learned(from: steps, lexicon: lexicon)
                XCTAssertEqual(entries.map { [$0.mishearing, $0.canonical] }, [], "\(name), \(lexiconName)")
                if entries.isEmpty { refused += 1 }
            }
        }
        print("correction traps\nrapid and unfinished edits: \(refused) of \(timelines.count * lexicons.count) refused")
    }

    func testFinishedCorrectionIsLearnedFromTheSameTimelines() {
        // The same machinery with a correction the user finished, so the refusals above are not an artifact.
        let finished: [(name: String, steps: [Step])] = [
            ("corrected, then dictating again", [.key(2), .read(2.25, "please open kodak today"), .dictate(2.5, "please open kodak today")]),
            ("corrected, then sent", [.key(2), .read(2.25, "please open kodak today"), .commit(2.5), .read(2.75, ""), .read(4, "")]),
            ("corrected, then left alone", [.key(2), .read(2.25, "please open kodak today"), .read(60, "please open kodak today")]),
        ]
        let lexicon = WordLexicon(words: ["please", "open", "today"])
        for (name, steps) in finished {
            XCTAssertEqual(learned(from: steps, lexicon: lexicon).map { [$0.mishearing, $0.canonical] }, [["codec", "kodak"]], name)
        }
    }
}
