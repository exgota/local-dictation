import TextProcessing
import XCTest
@testable import LocalDictation

final class VoiceSnippetInsertionTests: XCTestCase {
    /// The steps from a recognized text to the characters sent into a chat field, whose profile capitalizes sentences.
    @MainActor func testSavedTextKeepsItsLetterCaseWhereverTheCursorIs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"))
        settings.configuration.voiceSnippets = [
            VoiceSnippet(trigger: "my calendar link", expansion: "https://calendar.example/sam"),
            VoiceSnippet(trigger: "sign off", expansion: "Then again, Sam"),
        ]
        let pipeline = TranscriptPipeline(settings: settings, vocabularyURL: directory.appendingPathComponent("vocabulary.json"))
        func inserted(_ spoken: String, before: String) -> String {
            let prepared = pipeline.prepare(spoken, bundleIdentifier: "com.tinyspeck.slackmacgap")
            XCTAssertEqual(prepared.profile, .chat)
            return TextInserter.formattedText(
                prepared.finalText, profile: prepared.profile, snippets: prepared.snippets,
                surroundings: .init(before: before, after: "", beginsField: before.isEmpty))
        }

        XCTAssertEqual(inserted("my calendar link", before: ""), "https://calendar.example/sam")
        XCTAssertEqual(inserted("my calendar link", before: ". "), "https://calendar.example/sam")
        XCTAssertEqual(inserted("my calendar link", before: "at"), " https://calendar.example/sam")
        XCTAssertEqual(inserted("sign off", before: "ok"), " Then again, Sam")
        XCTAssertEqual(inserted("my calendar link works", before: ". "), "https://calendar.example/sam works.")
        // Words the user spoke are still fitted to the sentence around them.
        XCTAssertEqual(inserted("then use my calendar link", before: "ok"), " then use https://calendar.example/sam.")
    }
}
