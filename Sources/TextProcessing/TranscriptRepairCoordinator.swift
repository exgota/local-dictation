import Foundation

public struct TranscriptRepairRequest: Sendable {
    public let text: String
    public let vocabulary: VocabularyCorrections
    public let glossary: [String]

    public init(text: String, vocabulary: VocabularyCorrections, customTerms: [String] = []) {
        self.text = text
        self.vocabulary = vocabulary
        var seen = Set<String>()
        glossary = (vocabulary.corrections.map(\.canonical) + customTerms).compactMap {
            let term = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !term.isEmpty && seen.insert(term.lowercased()).inserted ? term : nil
        }
    }
}

public protocol TranscriptRepairing: Sendable {
    func repair(_ request: TranscriptRepairRequest) async throws -> String
}

public struct TranscriptRepairContext: Sendable {
    public let permitsRepair: Bool

    public init(bundleIdentifier: String?, profile: TranscriptProfile, wasSecure: Bool, secureInput: Bool,
                excludedApplications: Set<String>) {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { permitsRepair = false; return }
        // A formatting override in a known password manager must never opt it into model processing.
        permitsRepair = !wasSecure && !secureInput && profile.producesText
            && ProfileResolver().profile(forBundleIdentifier: bundleIdentifier).producesText
            && !excludedApplications.contains { $0.caseInsensitiveCompare(bundleIdentifier) == .orderedSame }
    }
}

/// Diagnostics contain only fixed reason codes and numeric transport status, never provider payloads.
public enum TranscriptRepairFailure: Error, Equatable {
    case http(Int), transport(Int), timeout, missingKey, invalidResponse, provider, rejected(TranscriptRepairValidator.Rejection)
}

public struct TranscriptRepairCoordinator: Sendable {
    public enum Stage: String, Sendable { case cloud, local }
    private let report: @Sendable (Stage, TranscriptRepairFailure) -> Void
    public let cloudTimeout: Duration
    public let localTimeout: Duration

    public init(cloudTimeout: Duration = .milliseconds(3500), localTimeout: Duration = .milliseconds(1500),
                report: @escaping @Sendable (Stage, TranscriptRepairFailure) -> Void = { _, _ in }) {
        self.report = report
        self.cloudTimeout = cloudTimeout
        self.localTimeout = localTimeout
    }

    public func repair(_ request: TranscriptRepairRequest, context: TranscriptRepairContext,
                       cloud: (any TranscriptRepairing)?, local: (any TranscriptRepairing)?,
                       recognizedAt: ContinuousClock.Instant = .now) async -> String {
        await repair(request, context: context, cloud: cloud, local: local, recognizedAt: recognizedAt, clock: ContinuousClock())
    }

    func repair<C: Clock>(_ request: TranscriptRepairRequest, context: TranscriptRepairContext,
                          cloud: (any TranscriptRepairing)?, local: (any TranscriptRepairing)?,
                          recognizedAt: C.Instant, clock: C) async -> String where C.Duration == Duration {
        guard context.permitsRepair, !request.text.isEmpty, cloud != nil || local != nil else { return request.text }
        let chunks = cloud == nil ? [] : Self.chunks(of: request.text)
        guard chunks.count > 1 else {
            return await repairChunk(request, cloud: cloud, local: local, recognizedAt: recognizedAt, clock: clock)
        }
        var results = chunks.map(\.text)
        await withTaskGroup(of: (Int, String).self) { group in
            var next = 0
            func enqueue(_ index: Int) {
                let part = TranscriptRepairRequest(text: chunks[index].text, vocabulary: request.vocabulary, customTerms: request.glossary)
                group.addTask { (index, await repairChunk(part, cloud: cloud, local: local, recognizedAt: recognizedAt, clock: clock)) }
            }
            // Two finalized pieces can overlap network latency. Preserve order and share one deadline.
            while next < min(2, chunks.count) { enqueue(next); next += 1 }
            while let (index, text) = await group.next() {
                results[index] = text
                if next < chunks.count && !Task.isCancelled { enqueue(next); next += 1 }
            }
        }
        guard !Task.isCancelled else { return request.text }
        return chunks.indices.map { results[$0] + chunks[$0].separator }.joined()
    }

    private static func chunks(of text: String) -> [(text: String, separator: String)] {
        var chunks: [(String, String)] = []
        var start = text.startIndex, cursor = start, words = 0
        while cursor < text.endIndex {
            let word = text[cursor...].prefix { !$0.isWhitespace }
            cursor = word.endIndex
            let separator = text[cursor...].prefix(while: \.isWhitespace)
            let end = cursor
            cursor = separator.endIndex
            if !word.isEmpty { words += 1 }
            guard words >= 120, cursor < text.endIndex else { continue }
            if !separator.contains(where: \.isNewline) {
                guard word.last.map({ ".!?".contains($0) }) == true else { continue }
                // A period between spoken initials belongs to the acronym, not a sentence boundary.
                let nextWord = text[cursor...].prefix { !$0.isWhitespace }
                if word.count == 2, word.last == ".", nextWord.count == 2, nextWord.last == "." { continue }
            }
            chunks.append((String(text[start..<end]), String(separator)))
            start = cursor
            words = 0
        }
        chunks.append((String(text[start...]), ""))
        return chunks
    }

    private func repairChunk<C: Clock>(_ request: TranscriptRepairRequest, cloud: (any TranscriptRepairing)?, local: (any TranscriptRepairing)?,
                                       recognizedAt: C.Instant, clock: C) async -> String where C.Duration == Duration {
        // Time spent queued behind earlier insertions must not consume the rest of the delivery watchdog.
        let cloudDeadline = recognizedAt.advanced(by: cloud == nil ? .zero : cloudTimeout)
        let deadline = cloudDeadline.advanced(by: local == nil ? .zero : localTimeout)
        for (stage, repairer, timeout) in [(Stage.cloud, cloud, cloudTimeout), (.local, local, localTimeout)] {
            guard !Task.isCancelled else { break }
            guard let repairer else { continue }
            let stageDeadline = stage == .cloud ? cloudDeadline : deadline
            let remaining = clock.now.duration(to: stageDeadline)
            guard remaining > .zero else { continue }
            do {
                let result = try await Self.withDeadline(min(timeout, remaining), clock: clock) { try await repairer.repair(request) }
                if let reason = TranscriptRepairValidator.rejection(of: result, for: request) {
                    report(stage, .rejected(reason))
                    return request.text
                }
                return result
            } catch is CancellationError {
                if Task.isCancelled { break }
            } catch let failure as TranscriptRepairFailure {
                report(stage, failure)
            } catch let error as URLError {
                report(stage, error.code == .timedOut ? .timeout : .transport(error.errorCode))
            } catch {
                report(stage, .provider)
            }
        }
        return request.text
    }

    /// A structured task group would wait for a losing provider that ignored cancellation.
    public static func withDeadline<T: Sendable>(_ duration: Duration,
                                                  operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withDeadline(duration, clock: ContinuousClock(), operation: operation)
    }

    private static func withDeadline<C: Clock, T: Sendable>(_ duration: Duration, clock: C,
                                                            operation: @escaping @Sendable () async throws -> T) async throws -> T
        where C.Duration == Duration {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<T, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = clock.now.advanced(by: duration)
        let worker = Task {
            do {
                try Task.checkCancellation()
                let result = try await operation()
                guard clock.now < deadline else { throw URLError(.timedOut) }
                continuation.yield(result)
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        let timer = Task {
            do { try await clock.sleep(until: deadline, tolerance: .zero) } catch { return }
            continuation.finish(throwing: URLError(.timedOut))
        }
        defer { worker.cancel(); timer.cancel(); continuation.finish() }
        var iterator = stream.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return result
    }
}
