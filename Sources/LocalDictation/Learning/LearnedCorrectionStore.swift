import Foundation
import TextProcessing

/// The learned corrections, backed by `learned-corrections.json` beside the settings file. The file is read again
/// whenever it changes on disk, so hand edits apply while the app runs. A file that cannot be read is never
/// overwritten: nothing is learned or applied until it reads again.
@MainActor final class LearnedCorrectionStore: ObservableObject {
    @Published private(set) var corrections = LearnedCorrections()
    @Published private(set) var isUnreadable = false

    let fileURL: URL
    private var loadedModificationDate: Date?

    /// Reads nothing until the corrections are first needed.
    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The applied corrections, for the vocabulary step.
    var activeVocabulary: VocabularyCorrections {
        refresh()
        return corrections.activeVocabulary
    }

    /// Reads the file if it changed since the last read.
    func refresh() {
        guard let modificationDate = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        else {
            loadedModificationDate = nil
            assign(LearnedCorrections(), isUnreadable: false)
            return
        }
        guard modificationDate != loadedModificationDate else { return }
        loadedModificationDate = modificationDate
        do {
            assign(try LearnedCorrections.load(from: fileURL), isUnreadable: false)
        } catch {
            dictationLog.error("learned-corrections.json could not be read; learned corrections are off until it can")
            assign(LearnedCorrections(), isUnreadable: true)
        }
    }

    /// Changes the corrections and writes them. Returns nil, and changes nothing, when the file is unreadable or the
    /// write fails.
    @discardableResult func update<Result>(_ change: (inout LearnedCorrections) -> Result) -> Result? {
        refresh()
        guard !isUnreadable else { return nil }
        var changed = corrections
        let result = change(&changed)
        guard changed != corrections else { return result }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try changed.save(to: fileURL)
            // The file holds words the user typed. Only the user may read it.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            loadedModificationDate = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
            corrections = changed
            return result
        } catch {
            dictationLog.error("learned-corrections.json could not be written: \(error.localizedDescription)")
            return nil
        }
    }

    /// Forgets that the user undid these swaps, so Names on screen may make them again.
    func removeBlockedBoosts(_ boosts: Set<LearnedCorrections.BlockedBoost>) {
        update { $0.blockedBoosts.removeAll { boosts.contains($0) } }
    }

    private func assign(_ loaded: LearnedCorrections, isUnreadable: Bool) {
        if corrections != loaded { corrections = loaded }
        if self.isUnreadable != isUnreadable { self.isUnreadable = isUnreadable }
    }
}
