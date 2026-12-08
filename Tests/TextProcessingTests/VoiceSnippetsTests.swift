import XCTest

@testable import TextProcessing

final class VoiceSnippetsTests: XCTestCase {
    private let snippets = [
        VoiceSnippet(trigger: "my calendly", expansion: "https://calendly.com/example/30min"),
        VoiceSnippet(trigger: "my address", expansion: "1 Infinite Loop, Cupertino"),
        VoiceSnippet(trigger: "my address at work", expansion: "One Apple Park Way"),
    ]

    func testWholeUtteranceIsReplacedExactly() {
        XCTAssertEqual(VoiceSnippetExpander.expand("My calendly.", snippets: snippets), "https://calendly.com/example/30min")
        XCTAssertEqual(VoiceSnippetExpander.expand("my CALENDLY!", snippets: snippets), "https://calendly.com/example/30min")
    }

    func testPhraseInsideADictationIsReplacedAtWordBoundaries() {
        XCTAssertEqual(VoiceSnippetExpander.expand("Book a slot at my calendly, thanks.", snippets: snippets),
                       "Book a slot at https://calendly.com/example/30min, thanks.")
        XCTAssertEqual(VoiceSnippetExpander.expand("Send it to my addressbook.", snippets: snippets), "Send it to my addressbook.")
    }

    func testLongerTriggerWins() {
        XCTAssertEqual(VoiceSnippetExpander.expand("Ship it to my address at work.", snippets: snippets), "Ship it to One Apple Park Way.")
        XCTAssertEqual(VoiceSnippetExpander.expand("Ship it to my address.", snippets: snippets), "Ship it to 1 Infinite Loop, Cupertino.")
    }

    func testTriggerPunctuationIsIgnored() {
        let snippets = [VoiceSnippet(trigger: "Sign-off, please", expansion: "Best regards")]
        XCTAssertEqual(VoiceSnippetExpander.expand("sign off please", snippets: snippets), "Best regards")
    }

    func testNoSnippetsOrNoMatchLeavesTextUnchanged() {
        XCTAssertEqual(VoiceSnippetExpander.expand("My calendly.", snippets: []), "My calendly.")
        XCTAssertEqual(VoiceSnippetExpander.expand("Nothing here.", snippets: snippets), "Nothing here.")
        XCTAssertEqual(VoiceSnippetExpander.expand("", snippets: snippets), "")
    }

    func testTextThatOpensWithSavedTextIsRecognized() {
        XCTAssertTrue(VoiceSnippetExpander.opensWithExpansion("https://calendly.com/example/30min", snippets: snippets))
        XCTAssertTrue(VoiceSnippetExpander.opensWithExpansion(" One Apple Park Way, then.", snippets: snippets))
        XCTAssertFalse(VoiceSnippetExpander.opensWithExpansion("Go to One Apple Park Way.", snippets: snippets))
        XCTAssertFalse(VoiceSnippetExpander.opensWithExpansion("One Apple Park Wayside", snippets: snippets))
        XCTAssertFalse(VoiceSnippetExpander.opensWithExpansion("one apple park way", snippets: snippets))
        XCTAssertFalse(VoiceSnippetExpander.opensWithExpansion("Anything", snippets: [VoiceSnippet(trigger: "blank", expansion: " ")]))
    }

    func testSnippetWithoutIdentifierDecodes() throws {
        let decoded = try JSONDecoder().decode([VoiceSnippet].self, from: Data(#"[{"trigger": "my calendly", "expansion": "x"}]"#.utf8))
        XCTAssertEqual(decoded.map(\.trigger), ["my calendly"])
    }
}
