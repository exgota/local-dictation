import DictationCore
import DictationEngine
import Foundation
import TextProcessing

extension EncoderComputeTarget: Codable {}

/// Settings for saving each transcript as a Markdown file in a dated folder, for reading by people and agents.
struct TranscriptFolderConfiguration: Codable, Equatable {
    var isEnabled = false
    /// A tilde is expanded to the home folder.
    var path = "~/Desktop/Transcripts"

    init() {}

    /// Each field falls back on its own, so one bad value does not reset the block.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = TranscriptFolderConfiguration()
        isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? nil ?? defaults.isEnabled
        path = (try? container.decodeIfPresent(String.self, forKey: .path)) ?? nil ?? defaults.path
    }

    var url: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }
}

/// A configurable keyboard shortcut.
enum ShortcutRole {
    case dictation, repaste, pause, edit
}

/// Settings for learning corrections from the user's edits to dictated text.
struct CorrectionLearningConfiguration: Codable, Equatable {
    /// Off until turned on, because learning reads the dictated field for a minute after each dictation.
    var isEnabled = false
    /// How many times the user must make the same correction before it is applied. A correction that does not sound
    /// like the original, or whose mishearing is made of real words, needs one more.
    var confirmationsRequired = 1

    static let confirmationChoices = 1...3

    init() {}

    /// Each field falls back on its own, so one bad value does not reset the block.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CorrectionLearningConfiguration()
        isEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? nil ?? defaults.isEnabled
        let confirmations = (try? container.decodeIfPresent(Int.self, forKey: .confirmationsRequired)) ?? nil
        confirmationsRequired = min(max(confirmations ?? defaults.confirmationsRequired, Self.confirmationChoices.lowerBound),
                                    Self.confirmationChoices.upperBound)
    }
}

/// Every user setting, stored as `settings.json`. Missing keys take their defaults, so the file can be edited by hand
/// and keeps working across versions that add settings. The one exception is `acceptsAdditionalTrigger`.
struct DictationConfiguration: Codable, Equatable {
    var trigger: TriggerKey = .function
    var triggerMode: TriggerMode = .toggle
    var repasteChord: KeyChord? = .defaultRepaste
    var pauseChord: KeyChord? = nil
    /// Starts Edit Mode on the selected text. Unassigned until the user records one, so no existing chord is taken.
    var editChord: KeyChord? = nil
    var editModifierChord: ModifierChord? = nil
    var editShortcut: RecordedShortcut? {
        get {
            if let editChord { return .key(editChord) }
            return editModifierChord.map(RecordedShortcut.modifiers)
        }
        set {
            switch newValue {
            case .key(let chord): (editChord, editModifierChord) = (chord, nil)
            case .modifiers(let chord): (editChord, editModifierChord) = (nil, chord)
            case nil: (editChord, editModifierChord) = (nil, nil)
            }
        }
    }
    var stopAndSubmitOnCommandReturn = false
    /// F18 also starts and stops dictation, for a mouse button mapped to it in the mouse's own software. On for a new
    /// installation only: a settings file without the key predates the option, and upgrading must not take a key away
    /// from every other application.
    var acceptsAdditionalTrigger = true
    /// Recording stops and transcribes after this long, in case a key-up was missed.
    var maximumRecordingMinutes = 20
    /// Core Audio device UID; nil selects the system default input.
    var inputDeviceIdentifier: String? = nil
    var stopsAfterSilence = false
    var silenceStopSeconds = 3.0
    /// Linear gain for the start and stop sounds, from 0, which turns them off, to 1. The default is the slider's
    /// midpoint, 6 dB below the level of the bundled files.
    var cueVolume = 0.5
    var computeTarget: EncoderComputeTarget = .neuralEngine
    var profiles = ProfileResolver()
    /// Takes effect only after the user installs the optional model.
    var vocabularyBoostingEnabled = true
    var vocabularyCorrectionsEnabled = false
    var correctionLearning = CorrectionLearningConfiguration()
    var textRepair = TextRepairConfiguration()
    var selectionEdit = SelectionEditConfiguration()
    /// Base URLs of OpenAI-compatible servers added under Provider keys, so a server stays listed while no task uses it.
    /// Settings written before the list existed read as none; a server a task already uses is listed regardless.
    var customServers: [String] = []
    /// Invalid shared exclusions or profiles prevent both features from processing text.
    var modelProcessingRestricted = false
    var keepsHistory = false
    var transcriptFolder = TranscriptFolderConfiguration()
    /// Spoken phrases replaced with saved text. Settings written before snippets existed read as none.
    var voiceSnippets: [VoiceSnippet] = []

    var hotkeyConfiguration: HotkeyConfiguration {
        HotkeyConfiguration(
            trigger: trigger, mode: triggerMode, repasteChord: repasteChord, pauseChord: pauseChord,
            additionalTrigger: acceptsAdditionalTrigger ? .mouseButtonTrigger : nil, editChord: editChord,
            editModifierChord: editChord == nil ? editModifierChord : nil,
            stopAndSubmitOnCommandReturn: stopAndSubmitOnCommandReturn && !commandReturnIsAssigned)
    }

    var commandReturnIsAssigned: Bool {
        [trigger.chord, editChord, repasteChord, pauseChord].contains(.commandReturn)
    }

    /// Whether `chord` is already assigned to a shortcut other than `role`. Two assignments of one chord leave one of
    /// them unreachable, because the event tap handles each key press once.
    func assignsChord(_ chord: KeyChord, toAnotherShortcutThan role: ShortcutRole) -> Bool {
        let assignments: [(ShortcutRole, KeyChord?)] = [
            (.dictation, trigger.chord), (.repaste, repasteChord), (.pause, pauseChord), (.edit, editChord),
        ]
        if stopAndSubmitOnCommandReturn, chord == .commandReturn { return true }
        if acceptsAdditionalTrigger, role != .dictation, chord == .mouseButtonTrigger { return true }
        return assignments.contains { $0.0 != role && $0.1 == chord }
    }

    /// Keys present in the file whose values could not be read and were replaced by defaults.
    var invalidKeys: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DictationConfiguration()
        var invalid: [String] = []
        func value<Value: Decodable>(_ key: CodingKeys, _ fallback: Value) -> Value {
            guard container.contains(key) else { return fallback }
            if let decoded = try? container.decode(Value.self, forKey: key) { return decoded }
            invalid.append(key.stringValue)
            return fallback
        }
        /// For optional settings an explicit null means "none"; only a missing key takes the default.
        func optional<Value: Decodable>(_ key: CodingKeys, _ fallback: Value?) -> Value? {
            guard container.contains(key) else { return fallback }
            if (try? container.decodeNil(forKey: key)) == true { return nil }
            if let decoded = try? container.decode(Value.self, forKey: key) { return decoded }
            invalid.append(key.stringValue)
            return fallback
        }
        trigger = value(.trigger, defaults.trigger)
        triggerMode = value(.triggerMode, defaults.triggerMode)
        repasteChord = optional(.repasteChord, defaults.repasteChord)
        pauseChord = optional(.pauseChord, defaults.pauseChord)
        stopAndSubmitOnCommandReturn = value(.stopAndSubmitOnCommandReturn, defaults.stopAndSubmitOnCommandReturn)
        editChord = optional(.editChord, defaults.editChord)
        editModifierChord = optional(.editModifierChord, defaults.editModifierChord)
        acceptsAdditionalTrigger = container.contains(.acceptsAdditionalTrigger)
            ? value(.acceptsAdditionalTrigger, defaults.acceptsAdditionalTrigger) : false
        maximumRecordingMinutes = min(1_440, max(1, value(.maximumRecordingMinutes, defaults.maximumRecordingMinutes)))
        inputDeviceIdentifier = optional(.inputDeviceIdentifier, defaults.inputDeviceIdentifier)
        stopsAfterSilence = value(.stopsAfterSilence, defaults.stopsAfterSilence)
        silenceStopSeconds = value(.silenceStopSeconds, defaults.silenceStopSeconds)
        cueVolume = min(max(value(.cueVolume, defaults.cueVolume), 0), 1)
        computeTarget = value(.computeTarget, defaults.computeTarget)
        profiles = value(.profiles, defaults.profiles)
        vocabularyBoostingEnabled = container.contains(.vocabularyBoostingEnabled) ? value(.vocabularyBoostingEnabled, false) : defaults.vocabularyBoostingEnabled
        vocabularyCorrectionsEnabled = value(.vocabularyCorrectionsEnabled, defaults.vocabularyCorrectionsEnabled)
        correctionLearning = value(.correctionLearning, defaults.correctionLearning)
        textRepair = value(.textRepair, defaults.textRepair)
        selectionEdit = value(.selectionEdit, defaults.selectionEdit)
        if invalid.contains(CodingKeys.selectionEdit.rawValue) { selectionEdit.mode = .appleIntelligence }
        customServers = value(.customServers, defaults.customServers)
        // An unreadable exclusion list cannot safely be replaced with an empty one.
        if invalid.contains(CodingKeys.textRepair.rawValue) || invalid.contains(CodingKeys.profiles.rawValue) {
            textRepair.mode = .off
            modelProcessingRestricted = true
            vocabularyBoostingEnabled = false
        }
        keepsHistory = value(.keepsHistory, defaults.keepsHistory)
        transcriptFolder = value(.transcriptFolder, defaults.transcriptFolder)
        voiceSnippets = value(.voiceSnippets, defaults.voiceSnippets)
        invalidKeys = invalid
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trigger, forKey: .trigger)
        try container.encode(triggerMode, forKey: .triggerMode)
        try container.encode(repasteChord, forKey: .repasteChord)
        try container.encode(pauseChord, forKey: .pauseChord)
        try container.encode(stopAndSubmitOnCommandReturn, forKey: .stopAndSubmitOnCommandReturn)
        try container.encode(editChord, forKey: .editChord)
        try container.encodeIfPresent(editModifierChord, forKey: .editModifierChord)
        try container.encode(acceptsAdditionalTrigger, forKey: .acceptsAdditionalTrigger)
        try container.encode(maximumRecordingMinutes, forKey: .maximumRecordingMinutes)
        try container.encode(inputDeviceIdentifier, forKey: .inputDeviceIdentifier)
        try container.encode(stopsAfterSilence, forKey: .stopsAfterSilence)
        try container.encode(silenceStopSeconds, forKey: .silenceStopSeconds)
        try container.encode(cueVolume, forKey: .cueVolume)
        try container.encode(computeTarget, forKey: .computeTarget)
        try container.encode(profiles, forKey: .profiles)
        try container.encode(vocabularyBoostingEnabled, forKey: .vocabularyBoostingEnabled)
        try container.encode(vocabularyCorrectionsEnabled, forKey: .vocabularyCorrectionsEnabled)
        try container.encode(correctionLearning, forKey: .correctionLearning)
        try container.encode(textRepair, forKey: .textRepair)
        try container.encode(selectionEdit, forKey: .selectionEdit)
        try container.encode(customServers, forKey: .customServers)
        try container.encode(keepsHistory, forKey: .keepsHistory)
        try container.encode(transcriptFolder, forKey: .transcriptFolder)
        try container.encode(voiceSnippets, forKey: .voiceSnippets)
    }

    private enum CodingKeys: String, CodingKey {
        case trigger, triggerMode, repasteChord, pauseChord, editChord, acceptsAdditionalTrigger, maximumRecordingMinutes, inputDeviceIdentifier
        case stopAndSubmitOnCommandReturn
        case editModifierChord
        case selectionEdit, customServers
        case stopsAfterSilence, silenceStopSeconds, cueVolume, computeTarget, profiles
        case vocabularyBoostingEnabled, vocabularyCorrectionsEnabled, correctionLearning, textRepair, keepsHistory, transcriptFolder, voiceSnippets
    }
}

/// File locations under Application Support.
enum ApplicationFiles {
    static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalDictation", isDirectory: true)
    }
    static var configurationURL: URL { supportDirectory.appendingPathComponent("settings.json") }
    static var vocabularyURL: URL { supportDirectory.appendingPathComponent("vocabulary.json") }
    static var historyURL: URL { supportDirectory.appendingPathComponent("history.sqlite") }
    /// Where the fixture recorder saves and `--selftest` reads by default.
    static var fixturesDirectory: URL { supportDirectory.appendingPathComponent("Fixtures", isDirectory: true) }
}

/// The settings the interface binds to, backed by `settings.json`. Changes in the interface are written to the file;
/// edits to the file by hand are picked up while the app runs.
@MainActor final class DictationSettings: ObservableObject {
    let modelCatalogs: CloudModelCatalogStore
    /// Kept beside the settings file, so a test or a diagnostic with its own settings file has its own corrections.
    let learnedCorrections: LearnedCorrectionStore
    @Published var failedTranscriptFolder: URL?
    @Published var pendingUpdateVersion: String?

    @Published var configuration: DictationConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            for purpose in TextModelPurpose.allCases {
                let current = configuration[keyPath: purpose.configuration]
                let previous = oldValue[keyPath: purpose.configuration]
                if current.mode != previous.mode || current.endpoint != previous.endpoint
                    || configuration.modelProcessingRestricted != oldValue.modelProcessingRestricted {
                    modelCatalogs.reset(purpose)
                } else if current != previous { modelCatalogs.clearFailures(purpose) }
            }
            if configuration.transcriptFolder != oldValue.transcriptFolder { failedTranscriptFolder = nil }
            if !isReloading { save() }
        }
    }
    @Published private(set) var lastFileError: String?
    /// Why the last write of `settings.json` failed; nil after a successful write. The change stays in effect until the
    /// app quits.
    @Published private(set) var saveFailure: String?

    private let fileURL: URL
    private var isReloading = false
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var fileWatcher: DispatchSourceFileSystemObject?

    init(fileURL: URL = ApplicationFiles.configurationURL, modelCatalogs: CloudModelCatalogStore = .init()) {
        self.modelCatalogs = modelCatalogs
        self.fileURL = fileURL
        learnedCorrections = LearnedCorrectionStore(
            fileURL: fileURL.deletingLastPathComponent().appendingPathComponent("learned-corrections.json"))
        configuration = DictationConfiguration()
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: fileURL.path) { reload() } else { save() }
        watchDirectory()
    }

    /// Reads without watching the file. Unreadable privacy settings suspend repair.
    nonisolated static func readConfiguration(fileURL: URL = ApplicationFiles.configurationURL) -> DictationConfiguration {
        do { return try JSONDecoder().decode(DictationConfiguration.self, from: Data(contentsOf: fileURL)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return DictationConfiguration() }
        catch {
            var restricted = DictationConfiguration()
            restricted.textRepair.mode = .off
            restricted.modelProcessingRestricted = true
            return restricted
        }
    }

    /// Writes the settings again after a failed save.
    func retrySave() { save() }

    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(configuration).write(to: fileURL, options: .atomic)
            saveFailure = nil
        } catch {
            saveFailure = error.localizedDescription
            dictationLog.error("settings.json could not be saved: \(error.localizedDescription)")
        }
    }

    /// Reads the file. An unreadable file is left untouched. Suspend repair until its privacy settings can be read.
    func reload() {
        do {
            let data = try Data(contentsOf: fileURL)
            var loaded = try JSONDecoder().decode(DictationConfiguration.self, from: data)
            let invalid = loaded.invalidKeys
            loaded.invalidKeys = []
            lastFileError = invalid.isEmpty
                ? nil : "settings.json has values that could not be read for \(invalid.joined(separator: ", ")); defaults are in use for those."
            if let lastFileError { dictationLog.error(lastFileError) }
            guard loaded != configuration else { return }
            isReloading = true
            configuration = loaded
            isReloading = false
            dictationLog.notice("settings reloaded from file")
        } catch {
            if !configuration.modelProcessingRestricted {
                var restricted = configuration
                restricted.textRepair.mode = .off
                restricted.modelProcessingRestricted = true
                isReloading = true
                configuration = restricted
                isReloading = false
            }
            lastFileError = "settings.json could not be read."
        }
    }

    /// Editors either rewrite the file in place or replace it atomically. The file is watched for the first, the
    /// directory for the second; after a replacement the file watcher is re-attached to the new file.
    private func watchDirectory() {
        directoryWatcher = makeWatcher(path: fileURL.deletingLastPathComponent().path, events: [.write]) { [weak self] in
            self?.reload()
            self?.watchFile()
        }
        watchFile()
    }

    private func watchFile() {
        fileWatcher?.cancel()
        fileWatcher = makeWatcher(path: fileURL.path, events: [.write, .extend, .delete, .rename]) { [weak self] in
            self?.reload()
            self?.watchFile()
        }
    }

    private func makeWatcher(path: String, events: DispatchSource.FileSystemEvent, handler: @escaping @MainActor () -> Void)
        -> DispatchSourceFileSystemObject?
    {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { handler() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}
