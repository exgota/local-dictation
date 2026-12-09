import DictationCore
import DictationEngine
import Foundation

/// Model readiness for the interface. Setup starts installation after both permissions are granted. The controller loads an installed
/// model at launch, after an installation and after a change of compute target, and reuses the loaded model for every
/// dictation.
@MainActor final class ModelController: ObservableObject {
    enum State: Equatable {
        case notInstalled
        case installing(InstallationProgress.Phase, fraction: Double)
        case loading
        case ready
        case failed(FailureStage, message: String)
    }

    /// Whether the download or the loading of a downloaded model failed.
    enum FailureStage: Equatable {
        case download, load
    }

    @Published private(set) var state: State = .notInstalled
    @Published private(set) var vocabularyModelState: State = .notInstalled
    let store: ModelStore
    private var transcriber: SpeechTranscriber?
    private var voiceActivity: VoiceActivityDetector?
    /// Available after the verified optional model loads. Speech readiness is independent.
    private(set) var vocabularyBooster: VocabularyBooster?
    private var vocabularyInstallation: Task<Void, Never>?
    private var installation: Task<Void, Never>?
    private var computeTarget: EncoderComputeTarget

    init(computeTarget: EncoderComputeTarget, store: ModelStore = ModelStore(rootDirectory: ModelStore.defaultRootDirectory)) {
        self.store = store
        self.computeTarget = computeTarget
        if store.isInstalled { load() }
        loadVocabularyBoosterIfInstalled()
    }

    var isReady: Bool { state == .ready }

    var statusDescription: String {
        switch state {
        case .notInstalled: return "Not installed"
        case .installing(let phase, let fraction): return "Installing (\(phase), \(Int(fraction * 100)) %)"
        case .loading: return "Loading"
        case .ready: return "Ready"
        case .failed(let stage, let message): return stage == .download ? "Download failed: \(message)" : "Load failed: \(message)"
        }
    }

    func install() {
        guard installation == nil else { return }
        state = .installing(.downloading, fraction: 0)
        let store = store
        installation = Task {
            do {
                try await store.install { progress in
                    Task { @MainActor in
                        if case .installing = self.state {
                            self.state = .installing(progress.phase, fraction: progress.fraction)
                        }
                    }
                }
                installation = nil
                load()
            } catch {
                installation = nil
                state = .failed(.download, message: error.localizedDescription)
            }
        }
    }

    func cancelInstallation() {
        installation?.cancel()
    }

    func setComputeTarget(_ target: EncoderComputeTarget) {
        guard target != computeTarget else { return }
        computeTarget = target
        if store.isInstalled { load() }
    }

    func load() {
        state = .loading
        let transcriber = SpeechTranscriber(
            compiledDirectory: store.revisionDirectory, vocabularyURL: store.vocabularyURL, computeTarget: computeTarget)
        self.transcriber = transcriber
        let voiceActivityModelURL = store.voiceActivityModelURL
        Task {
            do {
                try await transcriber.load()
                let voiceActivity = try VoiceActivityDetector(compiledModelURL: voiceActivityModelURL)
                do {
                    try await transcriber.warmUpIfIdle()
                } catch {
                    dictationLog.notice("Speech model warm-up failed: \(error.localizedDescription)")
                }
                guard self.transcriber === transcriber else { return }
                self.voiceActivity = voiceActivity
                state = .ready
                let store = self.store
                Task.detached(priority: .utility) {
                    do {
                        try store.removeObsoleteSpeechRevisions()
                    } catch {
                        dictationLog.notice("Could not remove an obsolete speech model: \(error.localizedDescription)")
                    }
                }
            } catch {
                guard self.transcriber === transcriber else { return }
                state = .failed(.load, message: error.localizedDescription)
            }
        }
    }

    func installVocabularyModel() {
        guard vocabularyInstallation == nil, vocabularyBooster == nil, vocabularyModelState != .loading else { return }
        vocabularyModelState = .installing(.downloading, fraction: 0)
        vocabularyInstallation = Task {
            defer { vocabularyInstallation = nil }
            do {
                try await store.installVocabularyModel { progress in
                    Task { @MainActor in
                        if case .installing = self.vocabularyModelState {
                            self.vocabularyModelState = .installing(progress.phase, fraction: progress.fraction)
                        }
                    }
                }
                loadVocabularyBoosterIfInstalled()
            } catch {
                vocabularyModelState = Task.isCancelled ? .notInstalled : .failed(.download, message: error.localizedDescription)
            }
        }
    }

    func cancelVocabularyInstallation() {
        vocabularyInstallation?.cancel()
    }

    private func loadVocabularyBoosterIfInstalled() {
        guard let directory = VocabularyBooster.installedModelDirectory(modelRoot: store.rootDirectory) else {
            vocabularyModelState = .notInstalled
            return
        }
        vocabularyModelState = .loading
        Task {
            do {
                try await store.verifyVocabularyModel()
                vocabularyBooster = try await VocabularyBooster.loadLocal(from: directory)
                vocabularyModelState = .ready
            } catch {
                vocabularyModelState = .failed(.load, message: error.localizedDescription)
            }
        }
    }

    /// A transcription that runs while recording. Nil until the model is ready. The vocabulary provider and block list
    /// are used only when the booster is loaded; the provider is not even started otherwise.
    func makeStreamingTranscription(
        vocabularyTermProvider: (@Sendable () async -> [String])? = nil, vocabularyBlockList: VocabularyBoostBlockList = .init(),
        onActivity: @escaping @Sendable (StreamingTranscription.Activity) -> Void
    ) -> StreamingTranscription? {
        guard state == .ready, let transcriber, let voiceActivity else { return nil }
        return StreamingTranscription(
            transcriber: transcriber, voiceActivity: voiceActivity, vocabularyBooster: vocabularyTermProvider == nil ? nil : vocabularyBooster,
            vocabularyTermProvider: vocabularyBooster == nil ? nil : vocabularyTermProvider,
            vocabularyBlockList: vocabularyBlockList, onActivity: onActivity)
    }
}

extension InstallationProgress.Phase {
    var displayName: String {
        switch self {
        case .downloading: return "Downloading"
        case .validating: return "Checking files"
        }
    }
}
