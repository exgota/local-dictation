import XCTest
@testable import DictationCore

final class VocabularyBoostingGuardTests: XCTestCase {
    func testSafetyGuardBlocksDigitDeletionAndMutation() {
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "50 customers", replacement: "Customer"))
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "20 customers", replacement: "Customer"))
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "12 customers.", replacement: "Customer"))
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "$450", replacement: "$4,500"))
        XCTAssertTrue(VocabularyEditSafetyGuard.isSafeReplacement(original: "9x ROS", replacement: "9x ROAS"))
        XCTAssertTrue(VocabularyEditSafetyGuard.isSafeReplacement(original: "Qwen 3 ASR", replacement: "Qwen3-ASR"))
    }

    func testSafetyGuardBlocksPolarityFlip() {
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "don't post", replacement: "do post"))
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "offline mode", replacement: "online mode"))
        XCTAssertFalse(VocabularyEditSafetyGuard.isSafeReplacement(original: "not enabled", replacement: "enabled"))
        XCTAssertTrue(VocabularyEditSafetyGuard.isSafeReplacement(original: "Vorel", replacement: "Vorrel"))
        XCTAssertTrue(VocabularyEditSafetyGuard.isSafeReplacement(original: "redest", replacement: "Redis"))
    }

    func testContextExtractorFiltersCommonWordsAndKeepsTechnicalAndProperTerms() {
        let screen = """
        Customer Account Settings Department Engineering Finance App Checklist Form
        Open StreamingTranscription.swift and check calculateProratedAmount in stripe_events_worker.py.
        Run /plan on Supabase, Quorvalytics, Vorrel, Tavrin, and ROAS metrics.
        """
        let terms = ContextVocabularyExtractor.extract(
            explicitTerms: ["T3 Code"],
            screenTexts: [screen],
            maxTerms: 12
        )
        XCTAssertEqual(terms.first, "T3 Code")
        XCTAssertTrue(terms.contains("StreamingTranscription.swift"))
        XCTAssertTrue(terms.contains("calculateProratedAmount"))
        XCTAssertTrue(terms.contains("stripe_events_worker.py"))
        XCTAssertTrue(terms.contains("/plan"))
        XCTAssertTrue(terms.contains("Supabase"))
        XCTAssertTrue(terms.contains("Quorvalytics"))
        XCTAssertTrue(terms.contains("Vorrel"))
        XCTAssertTrue(terms.contains("ROAS"))

        for blocked in ["Customer", "Account", "Settings", "Department", "Engineering", "Finance", "App", "Checklist", "Form"] {
            XCTAssertFalse(terms.contains(blocked), "Common UI word '\(blocked)' should be filtered out")
        }
    }

    func testContextExtractorRespectsCapAndDeduplicatesCaseInsensitively() {
        let terms = ContextVocabularyExtractor.extract(
            explicitTerms: ["Supabase", "supabase"],
            screenTexts: ["SUPABASE Datadog PagerDuty Kioxia Vantrel"],
            maxTerms: 3
        )
        XCTAssertEqual(terms.count, 3)
        XCTAssertEqual(terms[0], "Supabase")
    }
}
