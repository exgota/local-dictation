import Foundation
import TextProcessing
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Rewrites selected text by a spoken instruction. Kept apart from transcript repair, whose models and validator
/// refuse rewrites by design.
protocol SelectionEditing: Sendable {
    func edit(_ request: SelectionEditRequest) async throws -> String
}

enum SelectionEditFailure: Error, Equatable {
    case selectionTooLong(maximumCharacters: Int)
    case unavailable
    case refused
}

/// Apple Intelligence on this Mac. Plain-text generation only: guided generation with `@Generable` is very slow on
/// long requests on some models (FB24310823).
struct FoundationModelsSelectionEditor: SelectionEditing {
    /// The longest selection the on-device model can take, from its context size: about 5,200 characters with 4,096
    /// tokens, 11,400 with 8,192.
    static var maximumSelectionCharacters: Int {
        #if canImport(FoundationModels)
        return SelectionEditBudget.maximumSelectionCharacters(contextTokens: SystemLanguageModel.default.contextSize)
        #else
        return 0
        #endif
    }

    func edit(_ request: SelectionEditRequest) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 27, *), FoundationModelsRepairer.availability == .available {
            let limit = Self.maximumSelectionCharacters
            guard request.selection.count <= limit else { throw SelectionEditFailure.selectionTooLong(maximumCharacters: limit) }
            let tokens = SelectionEditBudget.responseTokenLimit(
                selectionCharacters: request.selection.count, asksForExpansion: request.asksForExpansion,
                ceiling: max(256, SystemLanguageModel.default.contextSize / 2))
            // Xcode 27 renamed the sampling parameter; CI also builds with the macOS 26 SDK.
            #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: tokens)
            #else
            let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: tokens)
            #endif
            try Task.checkCancellation()
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: SelectionEditPrompt.instructions)
            do {
                return try await session.respond(to: SelectionEditPrompt.message(for: request), options: options).content
            } catch let error as LanguageModelSession.GenerationError {
                switch error {
                case .exceededContextWindowSize: throw SelectionEditFailure.selectionTooLong(maximumCharacters: limit)
                case .refusal, .guardrailViolation: throw SelectionEditFailure.refused
                default: throw error
                }
            }
        }
        #endif
        throw SelectionEditFailure.unavailable
    }
}

/// The cloud provider configured for selection editing, used only with the user's consent for this application.
struct CloudSelectionEditor: SelectionEditing {
    let client: CloudRepairClient
    static let requestTimeout: TimeInterval = 20

    func edit(_ request: SelectionEditRequest) async throws -> String {
        let tokens = SelectionEditBudget.responseTokenLimit(selectionCharacters: request.selection.count,
                                                            asksForExpansion: request.asksForExpansion)
        return try await client.complete(SelectionEditPrompt.message(for: request),
                                         instructions: { SelectionEditPrompt.instructions },
                                         maximumTokens: tokens, timeout: Self.requestTimeout, purpose: .selectionEdit)
    }
}

/// Tries the consented cloud destination first, then Apple Intelligence if permitted.
enum SelectionEditBackend: Equatable {
    case cloud(TranscriptRepairPermission.Destination)
    case appleIntelligence

    static func plan(cloud: TranscriptRepairPermission.Destination?, localAvailability: AppleIntelligenceAvailability)
        -> [SelectionEditBackend]
    {
        var backends: [SelectionEditBackend] = []
        if let cloud { backends.append(.cloud(cloud)) }
        if localAvailability == .available { backends.append(.appleIntelligence) }
        return backends
    }
}

/// Runs one edit through the planned backends and validates the reply.
@MainActor struct SelectionEditService {
    enum Outcome: Equatable {
        case edited(String)
        case unchanged
        case failed(String)
    }

    /// The whole edit, every backend included, gives up after this long so the indicator never hangs.
    static let timeout: Duration = .seconds(30)
    static let perBackendTimeout: Duration = .seconds(22)

    let settings: DictationSettings

    func edit(_ request: SelectionEditRequest, target: InsertionTarget, permission: TranscriptRepairPermission) async -> Outcome {
        guard request.instruction.count <= SelectionEditBudget.maximumInstructionCharacters else {
            return .failed("The edit instruction was too long.")
        }
        let currentPermission: @MainActor @Sendable () -> TranscriptRepairPermission = { [settings] in
            permission.intersection(with: .current(for: target, configuration: settings.configuration, purpose: .selectionEdit))
        }
        let allowed = currentPermission()
        let backends = SelectionEditBackend.plan(cloud: allowed.cloud, localAvailability: allowed.local ? .available : .unsupported)
        guard !backends.isEmpty else { return .failed(Self.unavailableMessage) }
        var failure = Self.unavailableMessage
        let start = ContinuousClock.now
        for backend in backends {
            let remaining = Self.timeout - start.duration(to: .now)
            guard remaining > .zero, !Task.isCancelled else { break }
            guard let editor = editor(for: backend, currentPermission: currentPermission) else { continue }
            do {
                let reply = try await TranscriptRepairCoordinator.withDeadline(min(remaining, Self.perBackendTimeout)) {
                    try await editor.edit(request)
                }
                guard !Task.isCancelled, backend.isAllowed(by: currentPermission()) else { continue }
                switch SelectionEditValidator.validate(reply, for: request) {
                case .accepted(let text): return .edited(text)
                case .unchanged: return .unchanged
                case .rejected(let reason):
                    dictationLog.notice("selection edit backend=\(backend.logName) rejected=\(reason.rawValue)")
                    failure = "The model did not return a usable edit."
                }
            } catch let error as SelectionEditFailure {
                dictationLog.notice("selection edit backend=\(backend.logName) failure=\(String(describing: error))")
                switch error {
                case .selectionTooLong(let maximum): failure = "The selection is too long to edit here (limit \(maximum) characters)."
                case .refused: failure = "The model declined this edit."
                case .unavailable: break
                }
            } catch is CancellationError {
                if Task.isCancelled { break }
            } catch {
                let timedOut = (error as? URLError)?.code == .timedOut
                dictationLog.notice("selection edit backend=\(backend.logName) failure=\(timedOut ? "timeout" : "provider")")
                failure = timedOut ? "The edit took too long." : "The edit could not be completed."
            }
        }
        return .failed(failure)
    }

    static let unavailableMessage = "Edit selection needs Apple Intelligence or a cloud model. Choose one in Settings → AI."

    private func editor(for backend: SelectionEditBackend,
                        currentPermission: @escaping @MainActor @Sendable () -> TranscriptRepairPermission) -> (any SelectionEditing)? {
        guard backend.isAllowed(by: currentPermission()) else { return nil }
        switch backend {
        case .appleIntelligence:
            return FoundationModelsSelectionEditor()
        case .cloud(let destination):
            let purpose: TextModelPurpose = settings.configuration.selectionEdit.mode == .followRepair ? .repair : .selectionEdit
            let configuration = settings.configuration[keyPath: purpose.configuration]
            let catalogs = settings.modelCatalogs
            guard let model = configuration.resolvedModel(catalog: catalogs.models(for: destination.endpoint)) else { return nil }
            return CloudSelectionEditor(client: CloudRepairClient(
                endpoint: destination.endpoint, modelID: model, secrets: catalogs.secrets, session: catalogs.session,
                maySend: { @MainActor [settings] in
                    guard currentPermission().cloud == destination else { return false }
                    let current = settings.configuration
                    let purpose: TextModelPurpose = current.selectionEdit.mode == .followRepair ? .repair : .selectionEdit
                    return current[keyPath: purpose.configuration].resolvedModel(catalog: catalogs.models(for: destination.endpoint)) == model
                }))
        }
    }
}

private extension SelectionEditBackend {
    func isAllowed(by permission: TranscriptRepairPermission) -> Bool {
        switch self {
        case .cloud(let destination): permission.cloud == destination
        case .appleIntelligence: permission.local
        }
    }

    var logName: String {
        switch self {
        case .cloud: "cloud"
        case .appleIntelligence: "local"
        }
    }
}
