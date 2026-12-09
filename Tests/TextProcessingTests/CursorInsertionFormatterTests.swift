import XCTest

@testable import TextProcessing

final class CursorInsertionFormatterTests: XCTestCase {
    private let ordinary: Set<String> = ["then", "send", "it", "the", "report", "and"]

    private func format(
        _ text: String, before: String, after: String = "", beginsField: Bool = false, profile: TranscriptProfile = .chat
    ) -> String {
        CursorInsertionFormatter.format(
            text, surroundings: .init(before: before, after: after, beginsField: beginsField), profile: profile,
            adjustsCapitalization: profile.defaultOptions().capitalizeFirst, isOrdinaryWord: { [ordinary] in ordinary.contains($0) })
    }

    func testLeadingSpaceAfterAWord() {
        XCTAssertEqual(format("then send it.", before: "ok"), " then send it.")
        XCTAssertEqual(format("Send it.", before: "s.", profile: .verbatim), " Send it.")
        XCTAssertEqual(format("42 items", before: "7,", profile: .verbatim), " 42 items")
    }

    func testNoDoubleSpace() {
        XCTAssertEqual(format(" Then send it.", before: "d. "), "Then send it.")
        XCTAssertEqual(format("hello ", before: "a ", after: " b", profile: .verbatim), "hello")
    }

    func testNoSpaceAfterOpeningOrConnector() {
        XCTAssertEqual(format("report", before: " (", profile: .verbatim), "report")
        XCTAssertEqual(format("main", before: "e/", profile: .code), "main")
        XCTAssertEqual(format("name", before: " @", profile: .verbatim), "name")
    }

    func testSpaceAfterAClosingStraightQuoteOrBacktick() {
        XCTAssertEqual(format("then", before: "o\"", profile: .verbatim), " then")
        XCTAssertEqual(format("then", before: ".\"", profile: .verbatim), " then")
        XCTAssertEqual(format("then", before: "s'", profile: .verbatim), " then")
        XCTAssertEqual(format("then", before: "s`", profile: .code), " then")
        XCTAssertEqual(format("then", before: ")`", profile: .code), " then")
    }

    func testNoSpaceAfterAnOpeningStraightQuoteOrBacktick() {
        for before in [" \"", "\n'", " `", "(\"", "=\"", ":\"", "[`", "``", "\"'"] {
            XCTAssertEqual(format("main", before: before, profile: .code), "main", before)
        }
        XCTAssertEqual(format("main", before: "\"", beginsField: true, profile: .code), "main")
    }

    func testSpaceAfterAnEllipsisOrEmoji() {
        for before in ["t…", "k 🎉", "❤️", "👍🏽", "🇺🇸"] {
            XCTAssertEqual(format("then", before: before, profile: .verbatim), " then", before)
        }
        XCTAssertEqual(format(", then", before: " 🎉", profile: .verbatim), ", then")
        // "#" is an emoji to Unicode, and still starts an identifier here.
        XCTAssertEqual(format("name", before: " #", profile: .verbatim), "name")
    }

    func testClosingQuoteAtTheEndOfTheTextIsSeparatedFromTheNextWord() {
        XCTAssertEqual(format("say \"yes\"", before: "o ", after: "and", profile: .verbatim), "say \"yes\" ")
        XCTAssertEqual(format("say \"", before: "o ", after: "and", profile: .verbatim), "say \"")
        XCTAssertEqual(format("run `make`", before: "o ", after: "in", profile: .code), "run `make` ")
    }

    func testNoSpaceBeforePunctuation() {
        XCTAssertEqual(format(", and then", before: "ok", profile: .verbatim), ", and then")
    }

    func testMidSentenceCapitalIsUndoneForOrdinaryWords() {
        XCTAssertEqual(format("Then send it.", before: "ok"), " then send it.")
        XCTAssertEqual(format("Then send it.", before: "s,"), " then send it.")
    }

    func testNamesAndTheWordIKeepTheirCapitals() {
        XCTAssertEqual(format("Kioxia called.", before: "ok"), " Kioxia called.")
        XCTAssertEqual(format("I think so.", before: "ok"), " I think so.")
        XCTAssertEqual(format("I'm here.", before: "ok"), " I'm here.")
        XCTAssertEqual(format("API is down.", before: "ok"), " API is down.")
    }

    func testSentenceStartGetsACapital() {
        XCTAssertEqual(format("then send it.", before: ". "), "Then send it.")
        XCTAssertEqual(format("then send it.", before: "", beginsField: true), "Then send it.")
        XCTAssertEqual(format("then send it.", before: "x\n"), "Then send it.")
    }

    func testCapitalizationOnlyChangesForProfilesThatCapitalize() {
        XCTAssertEqual(format("Then send it", before: "ok", profile: .verbatim), " Then send it")
        XCTAssertEqual(format("then send it", before: ". ", profile: .code), "then send it")
    }

    func testFieldPunctuationAfterTheCaretReplacesTheDictatedPeriod() {
        XCTAssertEqual(format("send the report.", before: "o ", after: ". "), "send the report")
        XCTAssertEqual(format("send the report.", before: "o ", after: ", "), "send the report")
        XCTAssertEqual(format("send the report", before: "o ", after: "and", profile: .verbatim), "send the report ")
    }

    func testTerminalIsLeftAlone() {
        XCTAssertEqual(format("Then send it.", before: "ok", after: "x", profile: .terminal), "Then send it.")
        XCTAssertEqual(format(" git status ", before: "$ ", after: " ", profile: .terminal), " git status ")
    }

    func testUnreadableFieldIsLeftAlone() {
        XCTAssertEqual(CursorInsertionFormatter.format("Then send it.", surroundings: nil, profile: .chat, adjustsCapitalization: true),
                       "Then send it.")
    }

    func testSurroundingsKeepAtMostTwoCharacters() {
        let surroundings = CursorInsertionFormatter.Surroundings(before: "abcdef", after: "uvwxyz")
        XCTAssertEqual(surroundings.before, "ef")
        XCTAssertEqual(surroundings.after, "uv")
    }
}
