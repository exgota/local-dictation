import Carbon.HIToolbox
import DictationCore
import TextProcessing
import XCTest
@testable import LocalDictation

@MainActor final class ContextVocabularyTests: XCTestCase {
    private func pipeline() throws -> (TranscriptPipeline, DictationSettings) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"))
        let vocabularyFile = directory.appendingPathComponent("vocabulary.json")
        try VocabularyCorrections().save(to: vocabularyFile)
        return (TranscriptPipeline(settings: settings, vocabularyURL: vocabularyFile), settings)
    }

    private func target(_ bundleIdentifier: String, wasSecure: Bool = false) -> InsertionTarget {
        InsertionTarget(processIdentifier: 4242, applicationName: "App", bundleIdentifier: bundleIdentifier, focusedElement: nil,
                        wasSecure: wasSecure)
    }

    // MARK: Undo block pairs

    func testUndoingABoostedSwapBlocksItForTheNextDictation() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        let boosted = [VocabularyBoostReplacement(original: "super base", term: "Supabase")]
        let edit = ObservedEdit(before: "we use Supabase today", after: "we use super base today", beginsField: true)
        pipeline.learnCorrections(from: edit, applicationName: "Notes", bundleIdentifier: "com.apple.Notes",
                                  lexicon: WordLexicon(words: ["we", "use", "super", "base", "today"]), boostedReplacements: boosted)
        let stored = settings.learnedCorrections.corrections.blockedBoosts
        XCTAssertEqual(stored.map(\.term), ["Supabase"])
        // The next dictation's booster gets the block list built from the store, as `DictationController` builds it.
        let blockList = VocabularyBoostBlockList(stored.map { VocabularyBoostReplacement(original: $0.original, term: $0.term) })
        XCTAssertFalse(blockList.permits(original: "super base", term: "Supabase"))
        XCTAssertTrue(blockList.permits(original: "data base", term: "Database"))
    }

    func testNothingIsBlockedWhileLearningIsOff() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.vocabularyCorrectionsEnabled = true
        let edit = ObservedEdit(before: "we use Supabase today", after: "we use super base today", beginsField: true)
        XCTAssertNil(pipeline.learnCorrections(from: edit, applicationName: nil, bundleIdentifier: nil,
                                               boostedReplacements: [.init(original: "super base", term: "Supabase")]))
        XCTAssertTrue(settings.learnedCorrections.corrections.blockedBoosts.isEmpty)
    }

    // MARK: Privacy

    func testHarvestingIsOffForPasswordManagersSecureFieldsSuppressedAndExcludedApps() async {
        var configuration = DictationConfiguration()
        configuration.profiles.overrides["com.example.private"] = .suppressed
        configuration.textRepair.excludedApplications = ["com.example.excluded"]
        let learned = LearnedCorrections()
        for blocked in [target("com.1password.1password"), target("com.apple.TextEdit", wasSecure: true), target("com.example.private"),
                        target("com.example.excluded")] {
            let request = ContextVocabularyHarvester.request(for: blocked, configuration: configuration, learned: learned, manualTerms: ["Codex"])
            XCTAssertFalse(request.harvestsScreen, blocked.bundleIdentifier ?? "")
            XCTAssertFalse(request.harvestsDeveloper, blocked.bundleIdentifier ?? "")
            XCTAssertTrue(request.personalTerms.isEmpty)
            let terms = await ContextVocabularyHarvester.harvest(request)
            XCTAssertTrue(terms.isEmpty)
        }
        let none = ContextVocabularyHarvester.request(for: nil, configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertFalse(none.harvestsScreen)
    }

    func testDeveloperTierRunsOnlyInCodeEditorsAndTerminals() throws {
        try XCTSkipIf(IsSecureEventInputEnabled(), "another application holds Secure Event Input")
        let configuration = DictationConfiguration()
        let learned = LearnedCorrections()
        let editor = ContextVocabularyHarvester.request(for: target("com.microsoft.VSCode"), configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertTrue(editor.harvestsScreen)
        XCTAssertTrue(editor.harvestsDeveloper)
        let terminal = ContextVocabularyHarvester.request(for: target("com.mitchellh.ghostty"), configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertTrue(terminal.harvestsDeveloper)
        let notes = ContextVocabularyHarvester.request(for: target("com.apple.Notes"), configuration: configuration, learned: learned, manualTerms: [])
        XCTAssertTrue(notes.harvestsScreen)
        XCTAssertFalse(notes.harvestsDeveloper)
    }

    func testBlockedHarvestDiscardsEvenPreviouslyCapturedPersonalTerms() async {
        let request = ContextVocabularyRequest(
            processIdentifier: 0, bundleIdentifier: nil, focusedElement: nil, harvestsScreen: false, harvestsDeveloper: false,
            personalTerms: ["Codex", "codex", "Supabase", "Kioxia"], excludedTerms: ["kioxia"])
        let terms = await ContextVocabularyHarvester.harvest(request)
        XCTAssertTrue(terms.isEmpty)
    }

    func testPersonalTermsPutSameApplicationLearnedTermsBeforeManualOnes() {
        let learned = LearnedCorrections(corrections: [
            .init(mishearing: "codec", canonical: "Codex", observations: 4, isActive: true, applicationBundleIdentifier: "com.apple.Notes"),
            .init(mishearing: "super base", canonical: "Supabase", observations: 1, isActive: true, applicationBundleIdentifier: "com.apple.TextEdit"),
        ])
        let request = ContextVocabularyHarvester.request(
            for: target("com.apple.TextEdit"), configuration: DictationConfiguration(), learned: learned, manualTerms: ["Kioxia"])
        XCTAssertEqual(request.personalTerms, ["Supabase", "Codex", "Kioxia"])
    }

    func testSecureEventInputRejectsAllTiersEvenInAnAgentApp() async {
        let request = ContextVocabularyHarvester.request(for: target("com.t3tools.t3code"), configuration: .init(),
                                                        learned: .init(), manualTerms: ["Kioxia"], secureInput: true)
        XCTAssertFalse(request.harvestsScreen)
        XCTAssertFalse(request.harvestsDeveloper)
        let terms = await ContextVocabularyHarvester.provider(for: request)()
        XCTAssertTrue(terms.isEmpty)
    }

    func testTurningOffTheInstalledBoosterPersistsAndDisablesAllTiers() async throws {
        var configuration = try JSONDecoder().decode(DictationConfiguration.self, from: Data("{}".utf8))
        XCTAssertTrue(configuration.vocabularyBoostingEnabled)
        configuration.vocabularyBoostingEnabled = false
        let restored = try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertFalse(restored.vocabularyBoostingEnabled)
        let request = ContextVocabularyHarvester.request(for: target("com.openai.chat"), configuration: restored,
                                                        learned: .init(), manualTerms: ["Kioxia"])
        XCTAssertFalse(request.harvestsScreen)
        XCTAssertTrue(request.personalTerms.isEmpty)
        let result = await ContextVocabularyHarvester.provider(for: request)()
        XCTAssertTrue(result.isEmpty)
    }

    func testAgentProfilesAndWindowWalkAllowlist() {
        for identifier in ["com.anthropic.claudefordesktop", "com.openai.chat"] {
            XCTAssertEqual(ProfileResolver().profile(forBundleIdentifier: identifier), .chat)
        }
        for identifier in ["com.t3tools.t3code", "com.anthropic.claudefordesktop", "com.openai.chat", "com.google.Chrome",
                           "com.apple.Safari", "com.tinyspeck.slackmacgap", "com.todesktop.230313mzl4w4u92", "com.apple.Notes"] {
            XCTAssertTrue(WindowStaticText.supports(identifier))
        }
        XCTAssertFalse(WindowStaticText.supports("com.example.Unrelated"))
    }

    func testWindowWalkReadsOnlyVisibleTextLeavesOutsideChrome() {
        let viewport = CGRect(x: 0, y: 0, width: 200, height: 100)
        let roles = ["AXWindow", "AXWebArea", "AXToolbar", "AXButton", "AXMenu", "AXGroup", "AXGroup",
                     "AXHeading", "AXStaticText", "AXLink", "AXTextArea", "AXStaticText", "AXGroup"]
        let values: [Int: String] = [7: "Meeting at Kioxia", 8: "Use CoreML", 9: "DSP"]
        var read: [Int] = []
        let texts = WindowStaticText.collect(root: 0, mayRead: { true }, attributes: { (index: Int) -> WindowStaticText.Attributes? in
            .init(role: roles[index], subrole: index == 6 ? "AXLandmarkNavigation" : nil,
                  identifier: index == 5 ? "thread-sidebar" : nil, frame: index == 11 ? viewport.offsetBy(dx: 0, dy: 200) : viewport, hidden: index == 12)
        }, children: { index, _ in
            switch index {
            case 0: return [2, 3, 4, 5, 6, 1]
            case 1: return [7, 8, 9, 10, 11, 12]
            default: XCTFail("Descended into chrome or an input"); return []
            }
        }, value: { index, _ in
            read.append(index)
            return values[index]
        })
        XCTAssertEqual(read, [7, 8, 9])
        let terms = ContextVocabularyExtractor.screenTerms(in: texts, isOrdinaryWord: { ["meeting", "use"].contains($0) })
        XCTAssertEqual(Set(terms), ["Kioxia", "CoreML", "DSP"])
    }

    func testWindowWalkBoundsNodeCountTextAndTime() {
        let frame = CGRect(x: 0, y: 0, width: 40, height: 20)
        var visits = 0
        func sample(value: String, stopAt limit: Int) -> [String] {
            visits = 0
            return WindowStaticText.collect(root: 0, mayRead: { visits < limit }, attributes: { node in
                visits += 1
                return .init(role: node == 0 ? "AXWindow" : "AXStaticText", subrole: nil, identifier: nil, frame: frame)
            }, children: { _, requested in
                XCTAssertLessThan(requested, WindowStaticText.maximumNodes)
                return Array(1...1000)
            }, value: { _, _ in value })
        }
        XCTAssertEqual(sample(value: "X", stopAt: 1000).count, 119)
        XCTAssertEqual(visits, 120)
        XCTAssertEqual(sample(value: "X", stopAt: 7).count, 5)
        XCTAssertEqual(visits, 7)
        let large = sample(value: String(repeating: "x", count: 3200), stopAt: 1000)
        XCTAssertEqual(large.map(\.count).reduce(0, +), WindowStaticText.maximumCharacters)
        XCTAssertLessThanOrEqual(large.map(\.count).max() ?? 0, 800)
    }

    func testEmptyVisibleChildrenFallBackToChildrenButReadFailuresStop() {
        for status in [AXError.success, .attributeUnsupported, .noValue] {
            var requests: [String] = []
            let children = WindowStaticText.children { name -> (AXError, [Int]) in
                requests.append(name)
                return name == kAXVisibleChildrenAttribute ? (status, []) : (.success, [4, 5])
            }
            XCTAssertEqual(children, [4, 5])
            XCTAssertEqual(requests, [kAXVisibleChildrenAttribute, kAXChildrenAttribute])
        }
        for status in [AXError.success, .cannotComplete] {
            let children = WindowStaticText.children { name -> (AXError, [Int]) in
                XCTAssertEqual(name, kAXVisibleChildrenAttribute)
                return (status, status == .success ? [1] : [])
            }
            XCTAssertEqual(children, status == .success ? [1] : [])
        }
    }

    func testReadingRootSkipsBrowserChromeButKeepsAncestorClippingAndExclusions() {
        let window = CGRect(x: 0, y: 0, width: 300, height: 200)
        let scroll = window.insetBy(dx: 12, dy: 12)
        // Field -> inner scroll -> web area -> outer scroll -> browser wrapper -> window.
        let roles = ["AXTextArea", "AXScrollArea", "AXWebArea", "AXScrollArea", "AXUnknown", "AXWindow"]
        func root(roles: [String], focusedWindow: Int = 5, hidden: Int? = nil, allowsScrollAreaRoot: Bool = true) -> (Int, CGRect)? {
            WindowStaticText.readingRoot(window: focusedWindow, field: 0, allowsScrollAreaRoot: allowsScrollAreaRoot, mayRead: { true }, parent: {
                $0 + 1 < roles.count ? $0 + 1 : nil
            }, attributes: { index in
                .init(role: roles[index], subrole: nil, identifier: nil, frame: index == 3 ? scroll : window,
                      hidden: hidden == index)
            })
        }
        XCTAssertEqual(root(roles: roles)?.0, 2)
        XCTAssertEqual(root(roles: roles)?.1, scroll)
        XCTAssertNil(root(roles: roles, focusedWindow: 9))
        XCTAssertNil(root(roles: roles, hidden: 4))
        XCTAssertNil(root(roles: ["AXTextArea", "AXWebArea", "AXToolbar", "AXWindow"], focusedWindow: 3))
        XCTAssertEqual(root(roles: ["AXTextArea", "AXScrollArea", "AXGroup", "AXWindow"], focusedWindow: 3)?.0, 1)
        XCTAssertEqual(root(roles: ["AXTextArea", "AXScrollArea", "AXWindow"], focusedWindow: 2, allowsScrollAreaRoot: false)?.0, 2)
        XCTAssertEqual(root(roles: ["AXTextArea", "AXGroup", "AXWindow"], focusedWindow: 2)?.0, 2)
        var visits = 0
        let fallback = WindowStaticText.readingRoot(window: 5, field: 0, allowsScrollAreaRoot: false, mayRead: { true }, parent: { _ in 1 }, attributes: { _ in
            visits += 1
            return .init(role: "AXWebArea", subrole: nil, identifier: nil, frame: window)
        })
        XCTAssertEqual(fallback?.0, 5)
        XCTAssertEqual(visits, 32)
    }

    func testTextFrameAllowsOnePointOverflowButRejectsClippedAndOffscreenLabels() {
        let viewport = CGRect(x: 100, y: 100, width: 200, height: 100)
        let frames = [viewport, CGRect(x: 99, y: 99, width: 60, height: 15),
                      CGRect(x: 98, y: 100, width: 60, height: 15), CGRect(x: 95, y: 70, width: 4, height: 4)]
        let labels = WindowStaticText.collect(root: 0, mayRead: { true }, attributes: {
            .init(role: $0 == 0 ? "AXWebArea" : "AXStaticText", subrole: nil, identifier: nil, frame: frames[$0])
        }, children: { _, _ in [1, 2, 3] }, value: { index, _ in String(index) })
        XCTAssertEqual(labels, ["1"])
    }

    func testChromiumTextRolesRespectVisibilityAndSecureRegionsWithUnsupportedAttributes() throws {
        var noAttribute = AXError.attributeUnsupported
        let unsupported = try XCTUnwrap(AXValueCreate(.axError, &noAttribute))
        let viewport = CGRect(x: 0, y: 0, width: 100, height: 100)
        var point = viewport.origin
        var size = viewport.size
        let position = try XCTUnwrap(AXValueCreate(.cgPoint, &point))
        let dimensions = try XCTUnwrap(AXValueCreate(.cgSize, &size))
        let roles = ["AXWebArea", "AXHeading", "AXParagraph", "AXStaticText", "AXLink", "AXStaticText",
                     "AXGroup", "AXGroup", "AXGroup", "AXTextField", "AXGroup"]
        let strings = [1: ["AXTitle": "Heading", "AXValue": "unused"], 3: ["AXValue": "Text", "AXTitle": "unused"],
                       4: ["AXValue": "Link"], 5: ["AXValue": "", "AXTitle": "Fallback"]]
        var read: [Int] = []
        let sample = WindowStaticText.collect(root: 0, mayRead: { true }, attributes: { index in
            var values: [AnyObject] = [roles[index] as NSString, unsupported, unsupported, position, dimensions,
                                       unsupported, unsupported, unsupported]
            switch index {
            case 6: values[6] = kCFBooleanTrue
            case 7: values[7] = kCFBooleanFalse
            case 8: values[1] = "AXLandmarkNavigation" as NSString
            case 9: values[1] = kAXSecureTextFieldSubrole as NSString
            case 10: values[5] = "sidebar" as NSString
            default: break
            }
            return WindowStaticText.attributes(values)
        }, children: { node, _ in
            switch node {
            case 0: return [1, 2, 4, 5, 6, 7, 8, 9, 10]
            case 2: return [3]
            default: XCTFail("Entered an excluded subtree"); return []
            }
        }, value: { node, role in
            read.append(node)
            return WindowStaticText.label(role: role) { strings[node]?[$0] }
        })
        XCTAssertEqual(sample, ["Heading", "Text", "Link", "Fallback"])
        XCTAssertEqual(read, [1, 3, 4, 5])
    }

    func testDeveloperFilesRejectSymlinkedDirectoriesAndGitReferences() throws {
        let manager = FileManager.default
        let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: directory) }
        let metadata = directory.appendingPathComponent("metadata")
        try manager.createDirectory(at: metadata, withIntermediateDirectories: true)
        let head = metadata.appendingPathComponent("HEAD")
        try Data("ref: refs/heads/example".utf8).write(to: head)
        let linked = directory.appendingPathComponent(".git")
        try manager.createSymbolicLink(at: linked, withDestinationURL: metadata)
        XCTAssertNotNil(DeveloperContext.fileType(at: head.path, homeDirectory: directory.path))
        XCTAssertNil(DeveloperContext.fileType(at: linked.appendingPathComponent("HEAD").path, homeDirectory: directory.path))
        let linkedHead = directory.appendingPathComponent("HEAD")
        try manager.createSymbolicLink(at: linkedHead, withDestinationURL: head)
        XCTAssertNil(DeveloperContext.fileType(at: linkedHead.path, homeDirectory: directory.path))
    }

    func testAccessibilityWakeIsCachedPerPIDAndFallsBackOnlyWhenUnsupported() {
        let cache = AccessibilityEnablementCache()
        var writes: [String] = []
        for pid: pid_t in [7, 8, 7, 8, 9] {
            cache.enable(processIdentifier: pid) { attribute in
                writes.append("\(pid) \(attribute)")
                return pid == 8 && attribute == "AXManualAccessibility" ? .attributeUnsupported : .success
            }
        }
        XCTAssertEqual(writes, ["7 AXManualAccessibility", "8 AXManualAccessibility", "8 AXEnhancedUserInterface", "9 AXManualAccessibility"])
        cache.enable(processIdentifier: 10) { _ in .cannotComplete }
        var retried = false
        cache.enable(processIdentifier: 10) { _ in retried = true; return .success }
        XCTAssertTrue(retried)
    }

    // MARK: Voice snippets

    func testSettingsWithoutSnippetsStillRead() throws {
        let configuration = try JSONDecoder().decode(DictationConfiguration.self, from: Data(#"{"keepsHistory": true}"#.utf8))
        XCTAssertEqual(configuration.voiceSnippets, [])
        XCTAssertEqual(configuration.invalidKeys, [])
    }

    func testSnippetsRoundTripThroughSettings() throws {
        var configuration = DictationConfiguration()
        configuration.voiceSnippets = [VoiceSnippet(trigger: "my calendly", expansion: "https://calendly.com/example")]
        let decoded = try JSONDecoder().decode(DictationConfiguration.self, from: JSONEncoder().encode(configuration))
        XCTAssertEqual(decoded.voiceSnippets, configuration.voiceSnippets)
    }

    func testPipelineExpandsSnippetsButRepairSeesThePhrase() throws {
        let (pipeline, settings) = try pipeline()
        settings.configuration.profiles.defaultProfile = .chat
        settings.configuration.voiceSnippets = [VoiceSnippet(trigger: "my calendly", expansion: "https://calendly.com/example")]
        let prepared = pipeline.prepare("my calendly", bundleIdentifier: "com.apple.Notes")
        XCTAssertEqual(prepared.finalText, "https://calendly.com/example")
        XCTAssertEqual(prepared.unexpandedText, "My calendly.")
        XCTAssertEqual(pipeline.prepare("book my calendly please", bundleIdentifier: "com.apple.Notes").finalText,
                       "Book https://calendly.com/example please.")
    }
}
