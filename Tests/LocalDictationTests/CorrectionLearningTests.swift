import TextProcessing
import XCTest
@testable import LocalDictation

@MainActor final class CorrectionLearningTests: XCTestCase {
    private let dictated = "please open codec today"
    private let corrected = "please open codex today"
    private let lexicon = WordLexicon(words: ["please", "open", "today", "codex", "velvet", "tray", "trace", "last", "night", "ordered"])

    // MARK: Observer

    /// A text field that lives in the test.
    private final class Field {
        var value: String? = ""
        var insertionPoint: Int?
        var isProtected = false
        var isFocused = true
        var answers = true
        private(set) var valueReads = 0

        @MainActor var accessors: CorrectionObserver.Field {
            .init(
                isProtected: { self.isProtected }, isFocused: { self.isFocused },
                measure: {
                    guard self.answers, let value = self.value else { return nil }
                    return (value.utf16.count, self.insertionPoint.map { $0..<$0 })
                },
                value: {
                    self.valueReads += 1
                    return self.answers ? self.value : nil
                })
        }
    }

    private final class Recorder {
        var time: TimeInterval = 0
        var edits: [ObservedEdit] = []
        /// The passages reported as kept without an edit.
        var keptPassages: [String] = []
        var sources: [CorrectionObserver.Source] = []
    }

    private let source = CorrectionObserver.Source(applicationName: "Notes", bundleIdentifier: "com.apple.Notes")

    private func observer(_ recorder: Recorder, maximumFieldLength: Int = 50_000) -> CorrectionObserver {
        CorrectionObserver(clock: { recorder.time }, maximumFieldLength: maximumFieldLength) { conclusion, source in
            if let edit = conclusion.edit { recorder.edits.append(edit) } else if let kept = conclusion.keptPassage { recorder.keptPassages.append(kept) }
            if conclusion.edit != nil || conclusion.keptPassage != nil { recorder.sources.append(source) }
        }
    }

    /// Lets blocks already queued on the main queue run.
    private func turnMainQueue() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    func testObserverHoldsATimerOnlyWhileItFollowsAField() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        observer.keyPressed(isCommit: false, at: 0)
        observer.sample()
        observer.dictationStarted()
        observer.concludeBeforeInsertion()
        XCTAssertFalse(observer.hasScheduledTimer, "nothing to follow, nothing scheduled")

        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        XCTAssertTrue(observer.isObserving)
        XCTAssertTrue(observer.hasScheduledTimer)

        recorder.time = 3
        observer.keyPressed(isCommit: false, at: 3)
        field.value = corrected
        recorder.time = 3.25
        observer.sample()
        XCTAssertTrue(observer.hasScheduledTimer)
        XCTAssertTrue(recorder.edits.isEmpty)

        recorder.time = 60
        observer.sample()
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(recorder.edits, [ObservedEdit(before: dictated, after: corrected, beginsField: true)])
        XCTAssertEqual(recorder.sources, [source])

        // Keys and timers that arrive late find nothing.
        observer.keyPressed(isCommit: true, at: 61)
        observer.sample()
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(recorder.edits.count, 1)
    }

    func testUnchangedFieldEndsWithoutTimersAndReportsThePassageAsKept() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 60
        observer.sample()
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertTrue(recorder.edits.isEmpty)
        XCTAssertEqual(recorder.keptPassages, [dictated])
    }

    func testUnchangedPassageIsNotKeptWhenTheUserDictatesAgainOrLeaves() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 10
        observer.concludeBeforeInsertion()
        XCTAssertFalse(observer.isObserving)

        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        field.isFocused = false
        for time in stride(from: 11.0, through: 17, by: 1) {
            recorder.time = time
            observer.sample()
        }
        XCTAssertFalse(observer.isObserving)
        XCTAssertTrue(recorder.edits.isEmpty)
        XCTAssertTrue(recorder.keptPassages.isEmpty)
        XCTAssertTrue(recorder.sources.isEmpty)
    }

    func testMessageSentUnchangedReportsThePassageAsKept() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 4
        observer.keyPressed(isCommit: true, at: 4)
        field.value = ""
        for time in [4.25, 5.5] {
            recorder.time = time
            observer.sample()
        }
        XCTAssertFalse(observer.isObserving)
        XCTAssertTrue(recorder.edits.isEmpty)
        XCTAssertEqual(recorder.keptPassages, [dictated])
    }

    func testCancelStopsEverythingAndReportsNothing() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        observer.keyPressed(isCommit: false, at: 1)
        field.value = corrected
        recorder.time = 5
        observer.sample()
        observer.cancel()
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        observer.concludeBeforeInsertion()
        XCTAssertTrue(recorder.edits.isEmpty)
    }

    func testProtectedFieldIsNeverFollowed() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        field.isProtected = true
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(field.valueReads, 0)
    }

    func testObservationIsDiscardedOnceInputBecomesSecure() {
        for conclude in [false, true] {
            let recorder = Recorder(), field = Field()
            let observer = observer(recorder)
            field.value = dictated
            observer.begin(insertedText: dictated, field: field.accessors, source: source)
            observer.keyPressed(isCommit: false, at: 1)
            field.value = corrected
            recorder.time = 5
            observer.sample()
            let reads = field.valueReads
            field.isProtected = true
            recorder.time = 6
            if conclude { observer.concludeBeforeInsertion() } else { observer.sample() }
            XCTAssertFalse(observer.isObserving)
            XCTAssertFalse(observer.hasScheduledTimer)
            XCTAssertTrue(recorder.edits.isEmpty)
            XCTAssertEqual(field.valueReads, reads, "the field is not read while input is secure")
        }
    }

    func testTextWithoutAWordIsNotFollowed() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        observer.begin(insertedText: " …\n", field: field.accessors, source: source)
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
    }

    func testNewDictationStopsTheTimersAtOnceAndConcludesOnTheNextTurn() async {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 3
        observer.keyPressed(isCommit: false, at: 3)
        field.value = corrected
        recorder.time = 4
        let reads = field.valueReads

        observer.dictationStarted()
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(field.valueReads, reads, "starting a recording does not wait for the field")
        XCTAssertTrue(recorder.edits.isEmpty)

        await turnMainQueue()
        XCTAssertFalse(observer.isObserving)
        XCTAssertEqual(recorder.edits, [ObservedEdit(before: dictated, after: corrected, beginsField: true)])
    }

    func testConclusionQueuedForOneDictationLeavesTheNextObservationAlone() async {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        observer.dictationStarted()
        field.value = dictated + " " + dictated
        field.insertionPoint = field.value!.utf16.count
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        await turnMainQueue()
        XCTAssertTrue(observer.isObserving)
        XCTAssertTrue(observer.hasScheduledTimer)
        observer.cancel()
    }

    func testTextAboutToBeInsertedEndsTheObservationFirst() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 3
        observer.keyPressed(isCommit: false, at: 3)
        field.value = corrected
        recorder.time = 4
        observer.concludeBeforeInsertion()
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(recorder.edits.map(\.after), [corrected])
    }

    func testBeginningAgainDiscardsTheEarlierObservation() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        observer.keyPressed(isCommit: false, at: 1)
        field.value = corrected
        observer.begin(insertedText: "something else", field: field.accessors, source: source)
        recorder.time = 2
        observer.sample()
        XCTAssertFalse(observer.isObserving, "the new text is not in the field")
        XCTAssertTrue(recorder.edits.isEmpty)
    }

    func testReturnThatSendsTheMessageReportsTheCorrection() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 3
        observer.keyPressed(isCommit: false, at: 3)
        field.value = corrected
        recorder.time = 3.25
        observer.sample()
        observer.keyPressed(isCommit: true, at: 3.5)
        field.value = ""
        recorder.time = 3.75
        observer.sample()
        XCTAssertTrue(observer.isObserving)
        recorder.time = 5
        observer.sample()
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(recorder.edits.map(\.after), [corrected])
    }

    func testTextIsReadAgainOnlyWhenTheFieldMovedOrAKeyWasPressed() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        field.insertionPoint = dictated.utf16.count
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        XCTAssertEqual(field.valueReads, 1)
        for second in 1...5 {
            recorder.time = TimeInterval(second)
            observer.sample()
        }
        XCTAssertEqual(field.valueReads, 1)

        // Typing over one selected letter leaves the length and the insertion point where they were.
        observer.keyPressed(isCommit: false, at: 6)
        field.value = corrected
        recorder.time = 6.25
        observer.sample()
        XCTAssertEqual(field.valueReads, 2)
        recorder.time = 7.5
        observer.sample()
        XCTAssertEqual(field.valueReads, 2)

        field.insertionPoint = 3
        recorder.time = 8
        observer.sample()
        XCTAssertEqual(field.valueReads, 3)
        observer.concludeBeforeInsertion()
        XCTAssertEqual(recorder.edits.map(\.after), [corrected])
    }

    func testFieldBeyondTheLengthLimitIsNeverCopied() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder, maximumFieldLength: 100)
        field.value = String(repeating: "word ", count: 40) + dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 2
        observer.sample()
        XCTAssertEqual(field.valueReads, 0)
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
    }

    func testApplicationThatStopsAnsweringEndsTheObservation() {
        let recorder = Recorder(), field = Field()
        let observer = observer(recorder)
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        field.answers = false
        recorder.time = 5
        observer.sample()
        XCTAssertTrue(observer.isObserving)
        recorder.time = 6.25
        observer.sample()
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertTrue(recorder.edits.isEmpty)
    }

    func testReleasedObserverLeavesNoTimerBehind() {
        let recorder = Recorder(), field = Field()
        var observer: CorrectionObserver? = observer(recorder)
        weak let released = observer
        field.value = dictated
        observer?.begin(insertedText: dictated, field: field.accessors, source: source)
        observer?.keyPressed(isCommit: false, at: 1)
        observer = nil
        XCTAssertNil(released)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(recorder.edits.isEmpty)
    }

    func testScheduledTimersTakeTheReadings() {
        let recorder = Recorder(), field = Field()
        let observer = CorrectionObserver(clock: { recorder.time }, pollInterval: 0.02, keystrokeDelay: 0.01) { conclusion, _ in
            if let edit = conclusion.edit { recorder.edits.append(edit) }
        }
        field.value = dictated
        observer.begin(insertedText: dictated, field: field.accessors, source: source)
        recorder.time = 3
        observer.keyPressed(isCommit: false, at: 3)
        field.value = corrected
        recorder.time = 5
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(observer.isObserving)
        recorder.time = 61
        let deadline = Date().addingTimeInterval(2)
        while observer.isObserving, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertFalse(observer.isObserving)
        XCTAssertFalse(observer.hasScheduledTimer)
        XCTAssertEqual(recorder.edits.map(\.after), [corrected])
    }

    // MARK: Store

    private func settingsFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("settings.json")
    }

    private func touch(_ file: URL, secondsAhead: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(secondsAhead)], ofItemAtPath: file.path)
    }

    private func entry(_ mishearing: String, _ canonical: String, isActive: Bool = true) -> LearnedCorrections.Entry {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        return .init(mishearing: mishearing, canonical: canonical, isActive: isActive, firstObserved: date, lastObserved: date)
    }

    func testStoreKeepsItsFileBesideTheSettingsAndCreatesItOnlyWhenSomethingIsLearned() throws {
        let file = try settingsFile()
        let store = DictationSettings(fileURL: file).learnedCorrections
        XCTAssertEqual(store.fileURL, file.deletingLastPathComponent().appendingPathComponent("learned-corrections.json"))
        XCTAssertTrue(store.activeVocabulary.corrections.isEmpty)
        XCTAssertNotNil(store.update { _ in 7 })
        XCTAssertFalse(store.isUnreadable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))

        XCTAssertEqual(store.update { $0.corrections.append(self.entry("codec", "codex")); return 7 }, 7)
        XCTAssertEqual(try LearnedCorrections.load(from: store.fileURL), store.corrections)
        let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue, 0o600)
        XCTAssertEqual(store.activeVocabulary.apply(to: "open codec"), "open codex")
    }

    func testEditsToTheFileByHandApplyWhileTheAppRuns() throws {
        let store = LearnedCorrectionStore(fileURL: try settingsFile().deletingLastPathComponent().appendingPathComponent("learned-corrections.json"))
        store.update { $0.corrections.append(self.entry("codec", "codex")) }
        try LearnedCorrections(corrections: [entry("cloud code", "Claude Code")]).save(to: store.fileURL)
        try touch(store.fileURL, secondsAhead: 5)
        XCTAssertEqual(store.activeVocabulary.apply(to: "open codec in cloud code"), "open codec in Claude Code")

        try FileManager.default.removeItem(at: store.fileURL)
        XCTAssertTrue(store.activeVocabulary.corrections.isEmpty)
        XCTAssertTrue(store.corrections.corrections.isEmpty)
    }

    func testFileThatCannotBeReadIsNeverOverwritten() throws {
        let store = LearnedCorrectionStore(fileURL: try settingsFile().deletingLastPathComponent().appendingPathComponent("learned-corrections.json"))
        for (index, contents) in [#"{"version": 1, "corrections": ["#, #"{"version": 99, "corrections": []}"#].enumerated() {
            let unreadable = Data(contents.utf8)
            try unreadable.write(to: store.fileURL)
            try touch(store.fileURL, secondsAhead: TimeInterval(10 * (index + 1)))
            XCTAssertTrue(store.activeVocabulary.corrections.isEmpty)
            XCTAssertTrue(store.isUnreadable)
            XCTAssertNil(store.update { $0.corrections.append(self.entry("codec", "codex")) })
            XCTAssertEqual(try Data(contentsOf: store.fileURL), unreadable)
        }
        try LearnedCorrections(corrections: [entry("codec", "codex")]).save(to: store.fileURL)
        try touch(store.fileURL, secondsAhead: 40)
        XCTAssertEqual(store.activeVocabulary.apply(to: "open codec"), "open codex")
        XCTAssertFalse(store.isUnreadable)
        XCTAssertNotNil(store.update { $0.remove([$0.corrections[0].id]) })
        XCTAssertEqual(try LearnedCorrections.load(from: store.fileURL), LearnedCorrections())
    }

    // MARK: Settings

    func testLearningIsOffUntilTurnedOnAndBadValuesFallBackOneByOne() throws {
        func decode(_ json: String) throws -> DictationConfiguration {
            try JSONDecoder().decode(DictationConfiguration.self, from: Data(json.utf8))
        }
        XCTAssertEqual(try decode("{}").correctionLearning, CorrectionLearningConfiguration())
        XCTAssertFalse(CorrectionLearningConfiguration().isEnabled)
        XCTAssertEqual(CorrectionLearningConfiguration().confirmationsRequired, 1)
        XCTAssertEqual(try decode(#"{"correctionLearning":{}}"#).correctionLearning, CorrectionLearningConfiguration())

        for (value, expected) in [("2", 2), ("3", 3), ("9", 3), ("0", 1), ("-4", 1), (#""two""#, 1), ("null", 1)] {
            let learning = try decode("{\"correctionLearning\":{\"isEnabled\":true,\"confirmationsRequired\":\(value)}}").correctionLearning
            XCTAssertTrue(learning.isEnabled, value)
            XCTAssertEqual(learning.confirmationsRequired, expected, value)
        }
        XCTAssertFalse(try decode(#"{"correctionLearning":{"isEnabled":"yes","confirmationsRequired":2}}"#).correctionLearning.isEnabled)
        XCTAssertFalse(try decode(#"{"correctionLearning":true}"#).correctionLearning.isEnabled)

        var configuration = DictationConfiguration()
        configuration.correctionLearning.isEnabled = true
        configuration.correctionLearning.confirmationsRequired = 2
        let data = try JSONEncoder().encode(configuration)
        XCTAssertEqual(try JSONDecoder().decode(DictationConfiguration.self, from: data).correctionLearning, configuration.correctionLearning)
    }

    func testSettingIsWrittenToTheSettingsFile() throws {
        let file = try settingsFile()
        let settings = DictationSettings(fileURL: file)
        settings.configuration.correctionLearning.isEnabled = true
        XCTAssertTrue(DictationSettings.readConfiguration(fileURL: file).correctionLearning.isEnabled)
    }

    // MARK: Pipeline

    private func pipeline(vocabulary: VocabularyCorrections = .init()) throws -> (TranscriptPipeline, DictationSettings) {
        let file = try settingsFile()
        let settings = DictationSettings(fileURL: file)
        let vocabularyFile = file.deletingLastPathComponent().appendingPathComponent("vocabulary.json")
        try vocabulary.save(to: vocabularyFile)
        return (TranscriptPipeline(settings: settings, vocabularyURL: vocabularyFile), settings)
    }

    func testLearnedCorrectionsApplyOnlyWithCorrectionsOnAndAfterTheVocabulary() throws {
        let (pipeline, settings) = try pipeline(vocabulary: .init(corrections: [.init(canonical: "Codex", mishearings: ["codec"])]))
        settings.learnedCorrections.update {
            $0.corrections = [self.entry("codec", "Kodex"), self.entry("super base", "Supabase"), self.entry("ex why zee", "XYZ", isActive: false)]
        }
        let spoken = "open codec with super base for ex why zee"
        XCTAssertEqual(pipeline.prepare(spoken, bundleIdentifier: nil).finalText, spoken)
        settings.configuration.vocabularyCorrectionsEnabled = true
        XCTAssertEqual(pipeline.prepare(spoken, bundleIdentifier: nil).finalText, "open Codex with Supabase for ex why zee")
        // Applying does not depend on the learning toggle. Removing an entry is how a learned correction is turned off.
        XCTAssertFalse(settings.configuration.correctionLearning.isEnabled)
        settings.learnedCorrections.update { $0.remove(Set($0.corrections.map(\.id))) }
        XCTAssertEqual(pipeline.prepare(spoken, bundleIdentifier: nil).finalText, "open Codex with super base for ex why zee")
    }

    func testLearnedCorrectionsStayOutOfRepairRequests() throws {
        let (pipeline, settings) = try pipeline(vocabulary: .init(corrections: [.init(canonical: "Codex", mishearings: ["codec"])]))
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.learnedCorrections.update { $0.corrections = [self.entry("super base", "Supabase")] }
        let request = pipeline.repairRequest(for: "Open the file.")
        XCTAssertEqual(request.glossary, ["Codex"])
        XCTAssertEqual(request.vocabulary.corrections.map(\.canonical), ["Codex"])
    }

    func testEditIsLearnedOnlyWhileBothTogglesAreOn() throws {
        let (pipeline, settings) = try pipeline()
        let edit = ObservedEdit(before: dictated, after: corrected, beginsField: true)
        func learn() -> LearnedCorrections.Summary? {
            pipeline.learnCorrections(from: edit, applicationName: "Notes", bundleIdentifier: "com.apple.Notes", lexicon: lexicon)
        }
        for (corrections, learning) in [(false, false), (true, false), (false, true)] {
            settings.configuration.vocabularyCorrectionsEnabled = corrections
            settings.configuration.correctionLearning.isEnabled = learning
            let summary = learn()
            XCTAssertNil(summary)
            XCTAssertFalse(FileManager.default.fileExists(atPath: settings.learnedCorrections.fileURL.path))
        }
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        let summary = learn()
        XCTAssertEqual(summary, .init(activated: 1))
        let learned = try XCTUnwrap(settings.learnedCorrections.corrections.corrections.first)
        XCTAssertEqual([learned.mishearing, learned.canonical, learned.applicationName, learned.applicationBundleIdentifier],
                       ["codec", "codex", "Notes", "com.apple.Notes"])
        XCTAssertEqual(pipeline.prepare("then open codec again", bundleIdentifier: nil).finalText, "then open codex again")
    }

    func testConfirmationSettingDelaysTheCorrection() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        settings.configuration.correctionLearning.confirmationsRequired = 2
        let edit = ObservedEdit(before: dictated, after: corrected, beginsField: true)
        let first = pipeline.learnCorrections(from: edit, applicationName: nil, bundleIdentifier: nil, lexicon: lexicon)
        XCTAssertEqual(first, .init(proposed: 1))
        XCTAssertEqual(pipeline.prepare("then open codec again", bundleIdentifier: nil).finalText, "then open codec again")
        let second = pipeline.learnCorrections(from: edit, applicationName: nil, bundleIdentifier: nil, lexicon: lexicon)
        XCTAssertEqual(second, .init(activated: 1))
        XCTAssertEqual(pipeline.prepare("then open codec again", bundleIdentifier: nil).finalText, "then open codex again")
    }

    func testEditThatHoldsNoCorrectionWritesNothing() throws {
        let (pipeline, settings) = try pipeline(vocabulary: .init(corrections: [.init(canonical: "Codex", mishearings: ["codec"])]))
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        for (before, after) in [("we can ship today", "we can't ship today"), (dictated, dictated + " and then some"), (dictated, corrected)] {
            let summary = pipeline.learnCorrections(
                from: .init(before: before, after: after, beginsField: true), applicationName: nil, bundleIdentifier: nil, lexicon: lexicon)
            XCTAssertTrue(summary == nil || summary == .init(), before)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.learnedCorrections.fileURL.path))
    }

    func testPassageTheUserKeepsDropsTheProposalForItsWords() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        settings.configuration.correctionLearning.confirmationsRequired = 2
        let edit = ObservedEdit(before: dictated, after: corrected, beginsField: true)
        XCTAssertEqual(pipeline.learnCorrections(from: edit, keptPassage: corrected, applicationName: nil, bundleIdentifier: nil, lexicon: lexicon),
                       .init(proposed: 1))
        // A passage with other words changes nothing.
        XCTAssertEqual(pipeline.learnCorrections(from: nil, keptPassage: "then open the door", applicationName: nil, bundleIdentifier: nil),
                       .init())
        XCTAssertEqual(settings.learnedCorrections.corrections.corrections.map(\.mishearing), ["codec"])
        // The user dictated "codec" again and sent it as it was: they mean that word some of the time.
        XCTAssertEqual(pipeline.learnCorrections(from: nil, keptPassage: "Then open Codec, again.", applicationName: nil, bundleIdentifier: nil),
                       .init(declined: 1))
        XCTAssertTrue(settings.learnedCorrections.corrections.corrections.isEmpty)

        // An applied correction is never dropped this way: its mishearing cannot stand in a dictation it rewrote.
        settings.configuration.correctionLearning.confirmationsRequired = 1
        XCTAssertEqual(pipeline.learnCorrections(from: edit, keptPassage: corrected, applicationName: nil, bundleIdentifier: nil, lexicon: lexicon),
                       .init(activated: 1))
        XCTAssertEqual(pipeline.learnCorrections(from: nil, keptPassage: "then open codec again", applicationName: nil, bundleIdentifier: nil),
                       .init())
        XCTAssertEqual(settings.learnedCorrections.corrections.corrections.map(\.isActive), [true])
    }

    func testKeptPassageIsIgnoredWhileLearningIsOff() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.learnedCorrections.update { $0.corrections = [self.entry("codec", "codex", isActive: false)] }
        XCTAssertNil(pipeline.learnCorrections(from: nil, keptPassage: "open codec", applicationName: nil, bundleIdentifier: nil))
        XCTAssertEqual(settings.learnedCorrections.corrections.corrections.count, 1)
    }

    // MARK: Interface

    func testAllowingABlockedSwapAgainRemovesOnlyThatBlock() throws {
        let store = LearnedCorrectionStore(fileURL: try settingsFile().deletingLastPathComponent().appendingPathComponent("learned-corrections.json"))
        let customers = LearnedCorrections.BlockedBoost(term: "Kustomer", original: "customers", blocked: Date(timeIntervalSinceReferenceDate: 100))
        let everyWord = LearnedCorrections.BlockedBoost(term: "Kioxia", original: "", blocked: Date(timeIntervalSinceReferenceDate: 200))
        store.update {
            $0.corrections = [self.entry("codec", "codex")]
            $0.blockedBoosts = [everyWord, customers]
        }
        store.removeBlockedBoosts([customers])
        XCTAssertEqual(store.corrections.blockedBoosts, [everyWord])
        XCTAssertEqual(try LearnedCorrections.load(from: store.fileURL).blockedBoosts, [everyWord])
        XCTAssertEqual(store.corrections.corrections.map(\.canonical), ["codex"])
        XCTAssertEqual(LearnedCorrectionsSheet.replacedWords(customers), "customers")
        XCTAssertEqual(LearnedCorrectionsSheet.replacedWords(everyWord), "Any word")
    }

    func testStatusNamesTheObservationsStillNeeded() {
        var entry = LearnedCorrections.Entry(mishearing: "codec", canonical: "codex", observations: 3, isActive: true)
        XCTAssertEqual(LearnedCorrectionsSheet.status(entry, threshold: 1), "Applied, 3×")
        entry.isActive = false
        entry.observations = 1
        XCTAssertEqual(LearnedCorrectionsSheet.status(entry, threshold: 2), "1 of 2")
        entry.needsExtraConfirmation = true
        XCTAssertEqual(LearnedCorrectionsSheet.status(entry, threshold: 2), "1 of 3")
        // Held back by another spelling for the same words: it never reads as complete.
        entry.observations = 4
        XCTAssertEqual(LearnedCorrectionsSheet.status(entry, threshold: 1), "4 of 5")
    }
}
