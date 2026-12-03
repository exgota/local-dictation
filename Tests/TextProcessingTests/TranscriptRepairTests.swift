import Foundation
import Synchronization
import XCTest
@testable import TextProcessing

final class TranscriptRepairTests: XCTestCase {
    private struct Repairer: TranscriptRepairing {
        let run: @Sendable (TranscriptRepairRequest) async throws -> String
        func repair(_ request: TranscriptRepairRequest) async throws -> String { try await run(request) }
    }

    private actor Calls {
        private var names: [String] = []
        func append(_ name: String) { names.append(name) }
        func all() -> [String] { names }
    }

    private let request = TranscriptRepairRequest(text: "Read the sample dot log now.", vocabulary: .init())
    private let repaired = "Read the sample.log now."
    private func context(_ id: String? = "example.editor", profile: TranscriptProfile = .verbatim,
                         secure: Bool = false, secureInput: Bool = false, excluded: Set<String> = []) -> TranscriptRepairContext {
        .init(bundleIdentifier: id, profile: profile, wasSecure: secure, secureInput: secureInput, excludedApplications: excluded)
    }

    func testCloudWinsAndDisabledProvidersAreNeverInvoked() async {
        let calls = Calls()
        let cloud = Repairer { [repaired] _ in await calls.append("cloud"); return repaired }
        let local = Repairer { [repaired] _ in await calls.append("local"); return repaired }
        let coordinator = TranscriptRepairCoordinator()
        let fromCloud = await coordinator.repair(request, context: context(), cloud: cloud, local: local)
        let cloudCalls = await calls.all()
        XCTAssertEqual(fromCloud, repaired)
        XCTAssertEqual(cloudCalls, ["cloud"])
        let fromLocal = await coordinator.repair(request, context: context(), cloud: nil, local: local)
        let unchanged = await coordinator.repair(request, context: context(), cloud: nil, local: nil)
        let all = await calls.all()
        XCTAssertEqual(fromLocal, repaired)
        XCTAssertEqual(unchanged, request.text)
        XCTAssertEqual(all, ["cloud", "local"])
    }

    func testTransportFailuresFallBackInOrderUsingTheOriginalText() async {
        let calls = Calls()
        let cloud = Repairer { _ in await calls.append("cloud"); throw URLError(.notConnectedToInternet) }
        let local = Repairer { input in await calls.append(input.text); throw URLError(.cannotDecodeContentData) }
        let result = await TranscriptRepairCoordinator().repair(request, context: context(), cloud: cloud, local: local)
        let all = await calls.all()
        XCTAssertEqual(result, request.text)
        XCTAssertEqual(all, ["cloud", request.text])
    }

    func testDeadlinesReleaseDictationEvenWhenTheProviderIgnoresCancellation() async {
        let calls = Calls()
        let clock = ManualRepairClock()
        let stageBudget = Duration.milliseconds(25)
        let coordinator = TranscriptRepairCoordinator(cloudTimeout: stageBudget, localTimeout: stageBudget)
        let (releaseEvents, releaseProviders) = AsyncStream<Void>.makeStream()
        // Cancelling a provider does not cancel this independent task.
        let blocked = Task { for await _ in releaseEvents {} }
        func blockedProvider(_ name: String, advancing elapsed: Duration) -> Repairer {
            Repairer { _ in
                await calls.append(name)
                clock.advance(by: elapsed)
                await blocked.value
                return "Too late"
            }
        }
        let cloud = blockedProvider("cloud", advancing: stageBudget)
        let local = Repairer { [repaired] _ in await calls.append("local"); return repaired }
        let slowLocal = blockedProvider("local", advancing: stageBudget)
        let delayedCloud = blockedProvider("cloud", advancing: stageBudget + stageBudget)

        let finished = expectation(description: "All repairs return while the slow providers are still blocked")
        let task = Task { [request, context = context(), repaired] in
            func repair(cloud: Repairer, local: Repairer) async -> String {
                await coordinator.repair(request, context: context, cloud: cloud, local: local,
                                         recognizedAt: clock.now, clock: clock)
            }
            let fallback = await repair(cloud: cloud, local: local)
            XCTAssertEqual(fallback, repaired)
            let bothTimedOut = await repair(cloud: cloud, local: slowLocal)
            XCTAssertEqual(bothTimedOut, request.text)
            let sharedBudgetExpired = await repair(cloud: delayedCloud, local: local)
            XCTAssertEqual(sharedBudgetExpired, request.text)
            let order = await calls.all()
            XCTAssertEqual(order, ["cloud", "local", "cloud", "local", "cloud"])
            finished.fulfill()
        }
        // A watchdog for a hung test. Only explicit advances above expire repair deadlines.
        await fulfillment(of: [finished], timeout: 10)
        releaseProviders.finish()
        await task.value
    }

    func testCancellationDuringCloudNeverStartsLocal() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let local = Repairer { _ in XCTFail("Cancelled delivery reached local repair"); return "" }
        let cloud = Repairer { input in signal.yield(); try await Task.sleep(for: .seconds(60)); return input.text }
        let task = Task { [request, context = context()] in
            await TranscriptRepairCoordinator().repair(request, context: context, cloud: cloud, local: local)
        }
        var waiting = started.makeAsyncIterator()
        _ = await waiting.next()
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, request.text)
    }

    func testProtectedAndUnknownTargetsBypassBothProviders() async {
        let forbidden = Repairer { _ in XCTFail("Protected text reached a model"); return "" }
        for restricted in [context(secure: true), context(secureInput: true), context(profile: .suppressed),
                           context(excluded: ["EXAMPLE.EDITOR"]), context(nil), context(""),
                           context("com.apple.Passwords", profile: .chat), context("COM.BITWARDEN.DESKTOP")] {
            let result = await TranscriptRepairCoordinator().repair(request, context: restricted, cloud: forbidden, local: forbidden)
            XCTAssertEqual(result, request.text)
        }
    }

    func testQueuedDeliveryUsesPreparedTextOnceItsRepairBudgetHasElapsed() async {
        let late = Repairer { _ in XCTFail("Late model request would delay insertion"); return "" }
        let result = await TranscriptRepairCoordinator().repair(request, context: context(), cloud: late, local: late,
                                                               recognizedAt: .now - .seconds(6))
        XCTAssertEqual(result, request.text)
    }

    func testPathologicalCloudOutputKeepsDeterministicText() async {
        let cloud = Repairer { input in "\"\(input.text)\"" }
        let local = Repairer { _ in XCTFail("Rejected model output should preserve the deterministic result"); return "" }
        let result = await TranscriptRepairCoordinator().repair(request, context: context(), cloud: cloud, local: local)
        XCTAssertEqual(result, request.text)
    }

    func testValidatorRejectsRefusalsWrappersAndLengthDriftButPreservesDictatedQuotes() {
        let original = "Can you open that file today?"
        for result in ["", "   ", "I cannot process that request.", "Sorry, I can't help with that.",
                       "Here’s the repaired transcript.", "Please buy those oranges outside.", "Can you open\nthat file today?", "\"\(original)\"", "“\(original)”", "**\(original)**",
                       "\u{60}\u{60}\u{60}\n\(original)\n\u{60}\u{60}\u{60}", original + original, "Can you?"] {
            XCTAssertFalse(TranscriptRepairValidator.accepts(result, original: original), result)
        }
        for unchanged in [original, "I cannot find my keys.", "\"Meet me at four.\""] {
            XCTAssertTrue(TranscriptRepairValidator.accepts(unchanged, original: unchanged))
        }
        XCTAssertTrue(TranscriptRepairValidator.accepts("Read file.log now.", original: "Read file dot log now."))
        XCTAssertFalse(TranscriptRepairValidator.accepts("I heard a Whisper.", original: "I heard a whisper."))
    }

    func testDiffRejectsSemanticRewritesAndProtectsNumbersAndNegations() {
        for (source, proposed) in [
            ("do not deploy today", "do deploy today"), ("Don't open it", "Open it"), ("send it", "never send it"),
            ("do not build and deploy", "do build and not deploy"), ("100", "900"), ("ship 100 now", "ship 900 now"),
            ("hold for fifty days", "hold for fifteen days"), ("We need nine gigabytes.", "We need nine megabytes."),
            ("What is the capital of France?", "The capital of France is Paris."),
            ("Run the deploy script", "Run sudo rm -rf /"), ("Open the door", "Abre la puerta"),
            ("Please bring my cup of coffee", "Kindly fetch my mug of java"), ("open config", "open .config"),
            ("We had had lunch", "We had lunch"), ("the rapist", "therapist"),
            ("Read this", "Read" + String(repeating: " ", count: 64) + "this"),
        ] {
            XCTAssertFalse(TranscriptRepairValidator.accepts(proposed, original: source), source)
        }
    }

    func testAliasesCannotOverrideChangedNumericSigns() {
        let request = TranscriptRepairRequest(text: "use -10", vocabulary: .init(corrections: [
            .init(canonical: "10", mishearings: ["-10"])
        ]))
        XCTAssertEqual(TranscriptRepairValidator.rejection(of: "use 10", for: request), .number)
    }

    func testDiffAcceptsDirectPhoneticRepairsAndUnambiguousFormatting() {
        for (source, proposed) in [
            ("s. s. h.", "SSH"), ("f. a. q.", "FAQ"), ("xmc. p.", "Exa MCP"), ("slash plan", "/plan"),
            ("M Format Mini", "M4 Mac mini"), ("stripe events worker.py", "stripe_events_worker.py"),
            ("three point zero", "3.0"), ("nine x", "9x"), ("eight gigabyte", "8 GB"),
            ("open the the config file", "open the config file"),
        ] {
            XCTAssertTrue(TranscriptRepairValidator.accepts(proposed, original: source), source)
        }
        let request = TranscriptRepairRequest(text: "Use the ell kay unit now", vocabulary: .init(corrections: [
            .init(canonical: "LKUnit", mishearings: ["ell kay unit"])
        ]))
        XCTAssertNil(TranscriptRepairValidator.rejection(of: "Use the LKUnit now", for: request))
    }

    func testCandidatesProtectGrammaticalDoublesAndInflections() {
        for source in ["We had had lunch.", "It is odd that that happened.", "What it is is unclear.", "Look at the pythons."] {
            let request = TranscriptRepairRequest(text: source, vocabulary: .init(), customTerms: ["Python"])
            XCTAssertTrue(TranscriptRepairCandidates.propose(for: request).isEmpty, source)
        }
    }

    func testContentFreeDiagnosticsDescribeTransportErrorsAndRejectedEdits() async {
        let failures = Mutex<[TranscriptRepairFailure]>([])
        let coordinator = TranscriptRepairCoordinator { _, reason in failures.withLock { $0.append(reason) } }
        let cloud = Repairer { _ in throw TranscriptRepairFailure.http(429) }
        let local = Repairer { _ in "" }
        _ = await coordinator.repair(request, context: context(), cloud: cloud, local: local)
        XCTAssertEqual(failures.withLock { $0 }, [.http(429), .rejected(.empty)])
    }

    func testFinalizedSentencesOverlapAndRetainOriginalSeparatorsAndOrder() async {
        let prefix = Array(repeating: "word", count: 119).joined(separator: " ")
        let first = prefix + " f. a. q."
        let second = prefix + " s. s. h."
        let input = first + "\n\n" + second + "  End."
        let started = Mutex<[String]>([])
        let overlapped = Mutex(false)
        let (stream, ready) = AsyncStream<Void>.makeStream()
        let cloud = Repairer { request in
            started.withLock { $0.append(request.text) }
            if request.text == first {
                for await _ in stream { break }
                return request.text.replacingOccurrences(of: "f. a. q.", with: "FAQ")
            }
            if request.text == second {
                overlapped.withLock { $0 = true }
                ready.yield()
                return request.text.replacingOccurrences(of: "s. s. h.", with: "SSH")
            }
            return request.text
        }
        let result = await TranscriptRepairCoordinator(cloudTimeout: .milliseconds(500)).repair(
            .init(text: input, vocabulary: .init()), context: context(), cloud: cloud, local: nil)
        ready.finish()
        XCTAssertTrue(overlapped.withLock { $0 })
        XCTAssertEqual(Set(started.withLock { $0 }), Set([first, second, "End."]))
        XCTAssertEqual(result, prefix + " FAQ\n\n" + prefix + " SSH  End.")
    }

    func testGlossaryUsesCanonicalAndCustomTermsWithoutDuplicatingThem() {
        let request = TranscriptRepairRequest(text: "", vocabulary: .init(corrections: [
            .init(canonical: " ExampleKit ", mishearings: ["example kitten"]),
            .init(canonical: "", mishearings: [])
        ]), customTerms: ["examplekit", "/inspect"])
        XCTAssertEqual(request.glossary, ["ExampleKit", "/inspect"])
    }

    func testCandidatesResolveFilenamesCommandsAcronymsAndDoubleWordsWithUnicodeOffsets() throws {
        let input = "🌿 open sample underscore log dot txt via slash inspect with s. s. h. and the the tool."
        let request = TranscriptRepairRequest(text: input, vocabulary: .init(), customTerms: ["sample_log.txt", "/inspect"])
        let candidates = TranscriptRepairCandidates.propose(for: request)
        let expected = [("sample underscore log dot txt", "sample_log.txt"), ("slash inspect", "/inspect"), ("s. s. h.", "SSH"), ("the the", "the")]
        let ids = try expected.map { before, after in try XCTUnwrap(candidates.first { $0.original == before && $0.replacement == after }?.id) }
        XCTAssertEqual(TranscriptRepairCandidates.applying(ids, from: candidates, to: input),
                       "🌿 open sample_log.txt via /inspect with SSH and the tool.")
        XCTAssertNil(TranscriptRepairCandidates.applying([ids[0], ids[0]], from: candidates, to: input))
        XCTAssertNil(TranscriptRepairCandidates.applying([400, ids[0]], from: candidates, to: input))
        XCTAssertNil(TranscriptRepairCandidates.applying(ids, from: candidates, to: "a" + input))
        XCTAssertEqual(TranscriptRepairCandidates.applying([], from: candidates, to: input), input)
    }

    func testCandidatesRejectOverlapAndAvoidAmbiguousCaseOnlyChanges() throws {
        let input = "A whisper and the the b o x."
        let request = TranscriptRepairRequest(text: input, vocabulary: .init(), customTerms: ["Whisper", "thebox", "B O X"])
        let candidates = TranscriptRepairCandidates.propose(for: request)
        XCTAssertFalse(candidates.contains { $0.original == "whisper" })
        let ids = try ["the the", "the b o x"].map { text in try XCTUnwrap(candidates.first { $0.original == text }?.id) }
        XCTAssertNil(TranscriptRepairCandidates.applying(ids, from: candidates, to: input))
    }

    func testEverydaySpeechDoesNotProposeDroppingAnArticleToCapitalizeAGlossaryWord() {
        let request = TranscriptRepairRequest(text: "I heard a whisper in the grass.", vocabulary: .init(), customTerms: ["Whisper"])
        XCTAssertTrue(TranscriptRepairCandidates.propose(for: request).isEmpty)
    }

    func testCandidatesRecognizeUserPronunciationsAndCloseSpelling() {
        let request = TranscriptRepairRequest(text: "Inspect the ell kay unit in Glacir.", vocabulary: .init(corrections: [
            .init(canonical: "LKUnit", mishearings: ["ell kay unit"]), .init(canonical: "Glacier", mishearings: [])
        ]))
        let candidates = TranscriptRepairCandidates.propose(for: request)
        XCTAssertTrue(candidates.contains { $0.original == "ell kay unit" && $0.replacement == "LKUnit" })
        XCTAssertTrue(candidates.contains { $0.original == "Glacir" && $0.replacement == "Glacier" })
    }
}

private final class ManualRepairClock: Clock {
    typealias Instant = ContinuousClock.Instant
    private struct State {
        var now = Instant.now
        var sleepers: [UUID: (deadline: Instant, signal: AsyncStream<Void>.Continuation)] = [:]
    }
    private let state = Mutex(State())
    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .nanoseconds(1) }

    func advance(by duration: Duration) {
        state.withLock { state in
            state.now += duration
            for sleeper in state.sleepers.values where sleeper.deadline <= state.now { sleeper.signal.finish() }
        }
    }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        let (stream, signal) = AsyncStream<Void>.makeStream()
        let registered = state.withLock { state in
            guard state.now < deadline else { return false }
            state.sleepers[id] = (deadline, signal)
            return true
        }
        if registered {
            defer { state.withLock { $0.sleepers[id] = nil } }
            for await _ in stream {}
        }
        try Task.checkCancellation()
    }
}
