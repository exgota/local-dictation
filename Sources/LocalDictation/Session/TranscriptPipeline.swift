import DictationCore
import Foundation
import TextProcessing
import TranscriptHistory

/// What happens to a raw transcript before insertion: the target application's profile and the opt-in deterministic
/// steps. Also writes the opt-in history and transcript files.
@MainActor final class TranscriptPipeline: ObservableObject {
    @Published private(set) var historyRevision = 0
    /// Whether the history holds entries, whether or not new dictations are still saved to it, so saved dictations stay
    /// reachable to read or clear after history is turned off.
    @Published private(set) var hasStoredHistory = false
    struct Prepared {
        let profile: TranscriptProfile
        /// The text with voice snippets expanded, ready to insert.
        let finalText: String
        /// The text before snippet expansion. Repair edits this one, so a snippet's saved text never reaches a repair
        /// model, and the snippets are expanded again in the repaired text.
        var unexpandedText: String
        var snippets: [VoiceSnippet] = []

        init(profile: TranscriptProfile, finalText: String, unexpandedText: String? = nil, snippets: [VoiceSnippet] = []) {
            self.profile = profile
            self.finalText = finalText
            self.unexpandedText = unexpandedText ?? finalText
            self.snippets = snippets
        }
    }

    private let settings: DictationSettings
    private let vocabularyURL: URL
    private let processor = TranscriptProcessor()
    private var history: TranscriptHistoryStore?
    /// The parsed vocabulary file and the modification date it was read at, so a dictation parses the file only after
    /// it changes.
    private var cachedVocabulary: (modificationDate: Date, corrections: VocabularyCorrections)?

    init(settings: DictationSettings, vocabularyURL: URL = ApplicationFiles.vocabularyURL) {
        self.vocabularyURL = vocabularyURL
        self.settings = settings
    }

    /// The vocabulary file, seeded only when it does not exist. A file that does not parse is never overwritten:
    /// dictation uses the built-in list and the error is logged, so a typo cannot wipe hand-made corrections.
    var vocabulary: VocabularyCorrections {
        do {
            return try loadVocabulary()
        } catch {
            dictationLog.error("vocabulary.json could not be read, using the built-in list: \(error.localizedDescription)")
            return .seed
        }
    }

    /// Loads the vocabulary file, creating it from the seed if it does not exist. Throws if it exists but is unreadable.
    func loadVocabulary() throws -> VocabularyCorrections {
        let url = vocabularyURL
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            try VocabularyCorrections.seed.save(to: url)
            return .seed
        }
        let modificationDate = attributes[.modificationDate] as? Date
        if let cachedVocabulary, cachedVocabulary.modificationDate == modificationDate { return cachedVocabulary.corrections }
        let corrections = try VocabularyCorrections.load(from: url)
        cachedVocabulary = modificationDate.map { ($0, corrections) }
        return corrections
    }

    /// The corrections a dictation applies: the vocabulary file, then what was learned from the user's own edits.
    /// Learned corrections stay out of `repairRequest`, so they are never part of a cloud request.
    var appliedCorrections: VocabularyCorrections {
        vocabulary.merging(settings.learnedCorrections.activeVocabulary)
    }

    /// Records what the user did with a dictation after it was inserted: the words they changed, and the passage they
    /// kept, which drops a proposal whose mishearing still stands in it. The lexicon defaults to the system spell
    /// checker, which answers on the main thread. Returns nil when learning is off or there is nothing to record.
    ///
    /// An edit that removes a word the acoustic booster put in, from `boostedReplacements`, blocks that replacement for
    /// later dictations.
    @discardableResult func learnCorrections(
        from edit: ObservedEdit?, keptPassage: String? = nil, applicationName: String?, bundleIdentifier: String?,
        lexicon: WordLexicon? = nil, boostedReplacements: [VocabularyBoostReplacement] = []
    ) -> LearnedCorrections.Summary? {
        let configuration = settings.configuration
        guard configuration.correctionLearning.isEnabled, configuration.vocabularyCorrectionsEnabled else { return nil }
        let findings = edit.map { CorrectionExtractor.findings(in: $0, lexicon: lexicon ?? .spellChecked) } ?? []
        guard !findings.isEmpty || keptPassage != nil else { return nil }
        let vocabulary = self.vocabulary
        let boosted = boostedReplacements.map { LearnedCorrections.BlockedBoost(term: $0.term, original: $0.original) }
        var blocked = 0
        let summary = settings.learnedCorrections.update {
            blocked = $0.recordBoostReversals(findings, boosted: boosted)
            return $0.record(findings, keptText: keptPassage, confirmationsRequired: configuration.correctionLearning.confirmationsRequired,
                      vocabulary: vocabulary, applicationName: applicationName, applicationBundleIdentifier: bundleIdentifier)
        }
        if blocked > 0 { dictationLog.notice("boosted replacements blocked: \(blocked)") }
        // Counts only. The log never holds dictated or typed words.
        if let summary, summary != .init() {
            dictationLog.notice("corrections learned: \(summary.activated) applied, \(summary.proposed) awaiting confirmation, \(summary.retired) retired, \(summary.declined) declined")
        }
        return summary
    }

    func prepare(_ rawText: String, bundleIdentifier: String?) -> Prepared {
        let configuration = settings.configuration
        let profile = configuration.profiles.profile(forBundleIdentifier: bundleIdentifier)
        guard profile.producesText else { return Prepared(profile: profile, finalText: "") }
        let text = processor.process(
            rawText, options: profile.defaultOptions(vocabularyCorrectionsEnabled: configuration.vocabularyCorrectionsEnabled),
            corrections: configuration.vocabularyCorrectionsEnabled ? appliedCorrections : VocabularyCorrections())
        return Prepared(profile: profile, finalText: VoiceSnippetExpander.expand(text, snippets: configuration.voiceSnippets),
                        unexpandedText: text, snippets: configuration.voiceSnippets)
    }

    func repairRequest(for text: String) -> TranscriptRepairRequest {
        let configuration = settings.configuration
        guard configuration.vocabularyCorrectionsEnabled else { return .init(text: text, vocabulary: .init()) }
        return .init(text: text, vocabulary: vocabulary, customTerms: configuration.textRepair.customTerms)
    }

    func repair(_ prepared: Prepared, target: InsertionTarget, permission: TranscriptRepairPermission,
                recognizedAt: ContinuousClock.Instant) async -> String {
        let configuration = settings.configuration
        let context = TranscriptRepairPermission.context(for: target, configuration: configuration)
        let currentPermission: @MainActor @Sendable () -> TranscriptRepairPermission = { [settings] in
            permission.intersection(with: .current(for: target, configuration: settings.configuration))
        }
        let allowed = currentPermission()
        guard allowed != .init(), context.permitsRepair else { return prepared.finalText }
        let request = repairRequest(for: prepared.unexpandedText)
        let repair = configuration.textRepair
        let catalogs = settings.modelCatalogs
        let cloud: CloudRepairClient? = allowed.cloud.flatMap { destination in
            guard let model = repair.resolvedModel(catalog: catalogs.models(for: destination.endpoint)) else { return nil }
            return CloudRepairClient(endpoint: destination.endpoint, modelID: model, secrets: catalogs.secrets, session: catalogs.session,
                report: { @MainActor [settings] failure in catalogs.record(failure, for: repair, in: settings) },
                maySend: { @MainActor [settings] in
                    currentPermission().cloud == destination && (request.glossary.isEmpty || settings.configuration.vocabularyCorrectionsEnabled)
                })
        }
        let local = allowed.local ? FoundationModelsRepairer(mayRepair: { await currentPermission().local }) : nil
        let coordinator = TranscriptRepairCoordinator { stage, failure in
            dictationLog.notice("repair stage=\(stage.rawValue) failure=\(failure)")
        }
        var repairInput = request
        if allowed.cleanupTagger, !Task.isCancelled, !request.text.isEmpty,
           let tagged = await HexCleanupRuntime.shared.clean(request.text, protectedTerms: request.glossary + prepared.snippets.map(\.trigger)),
           !tagged.isEmpty, tagged != request.text {
            guard !Task.isCancelled, currentPermission().cleanupTagger,
                  request.glossary.isEmpty || settings.configuration.vocabularyCorrectionsEnabled else { return prepared.finalText }
            repairInput = .init(text: tagged, vocabulary: request.vocabulary, customTerms: request.glossary)
        }
        let result = await coordinator.repair(repairInput, context: context, cloud: cloud, local: local, recognizedAt: recognizedAt)
        let finalPermission = currentPermission()
        guard finalPermission != .init(), allowed.cloud == finalPermission.cloud,
              repairInput.text == request.text || (!Task.isCancelled && finalPermission.cleanupTagger),
              request.glossary.isEmpty || settings.configuration.vocabularyCorrectionsEnabled else { return prepared.finalText }
        return VoiceSnippetExpander.expand(result, snippets: prepared.snippets)
    }

    /// Appends to the history and the transcript folder when they are turned on. Failures are logged and never block
    /// dictation.
    func record(
        rawText: String, finalText: String, durationSeconds: Double, applicationName: String?, bundleIdentifier: String?,
        style: TranscriptProfile
    ) async {
        let folder = settings.configuration.transcriptFolder
        if folder.isEnabled {
            do {
                _ = try TranscriptArchive.write(
                    rawText: rawText, finalText: finalText, date: Date(), durationSeconds: durationSeconds,
                    applicationName: applicationName, bundleIdentifier: bundleIdentifier, style: style.rawValue, folder: folder.url)
                settings.failedTranscriptFolder = nil
            } catch {
                settings.failedTranscriptFolder = folder.url
                dictationLog.error("transcript file not written")
            }
        }
        guard settings.configuration.keepsHistory else { return }
        do {
            let store = try historyStore()
            try await store.append(TranscriptHistoryEntry(
                timestamp: Date(), durationSeconds: durationSeconds, rawText: rawText, finalText: finalText,
                applicationBundleIdentifier: bundleIdentifier, applicationName: applicationName))
            historyRevision += 1
            hasStoredHistory = true
        } catch {
            dictationLog.error("history append failed: \(error.localizedDescription)")
        }
    }

    /// Reads whether the history holds entries. A missing database is not created.
    func refreshStoredHistory() async {
        guard history != nil || FileManager.default.fileExists(atPath: ApplicationFiles.historyURL.path) else {
            hasStoredHistory = false
            return
        }
        do { hasStoredHistory = try await !historyStore().recentEntries(limit: 1).isEmpty }
        catch { dictationLog.error("history could not be read: \(error.localizedDescription)") }
    }

    /// Records the entry count the history window just read, after a deletion or a clear.
    func noteStoredHistory(count: Int) { hasStoredHistory = count > 0 }

    func historyStore() throws -> TranscriptHistoryStore {
        if let history { return history }
        let store = try TranscriptHistoryStore(databaseURL: ApplicationFiles.historyURL)
        history = store
        return store
    }

    /// "Fix this everywhere": adds a mishearing to the vocabulary file and turns corrections on.
    func addCorrection(canonical: String, mishearing: String) throws {
        // Strict load: an unreadable file is reported rather than replaced by the seed plus one entry.
        try loadVocabulary().adding(canonical: canonical, mishearing: mishearing).save(to: vocabularyURL)
        settings.configuration.vocabularyCorrectionsEnabled = true
    }
}
