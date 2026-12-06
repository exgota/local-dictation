import SwiftUI
import TextProcessing

struct RepairKeyControls: View {
    @ObservedObject var settings: DictationSettings
    @ObservedObject var catalogs: CloudModelCatalogStore
    let endpoint: RepairEndpoint?
    let focused: FocusState<SettingsAnchor?>.Binding
    @State private var draft = ""
    @State private var confirmsRemoval = false
    @State private var feedback = ""
    @State private var feedbackColor = Color.secondary
    @State private var testIdentifier: UUID?

    private var repair: TextRepairConfiguration { settings.configuration.textRepair }
    private var saved: Bool { catalogs.location != nil }
    private var key: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var modelID: String? { repair.resolvedModel(catalog: catalogs.models(for: repair.endpoint)) }
    private var persistentError: String? {
        if catalogs.status == .unreadableKey { return "Couldn’t read the saved key. Enter it again to replace it." }
        if catalogs.problem == .rejectedKey { return "The provider rejected this key." }
        if catalogs.problem == .missingModel { return "Model not found." }
        return nil
    }

    var body: some View {
        LabeledContent("API key:") { VStack(alignment: .leading, spacing: 6) {
            HStack {
                SecureField("API key", text: $draft, prompt: Text(saved ? "Replace saved key" : (repair.provider == .custom ? "Optional" : "Enter API key")))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 200).accessibilityLabel("API key for \(repair.provider.displayName)")
                    .focused(focused, equals: .key).onSubmit(save)
                    .onChange(of: draft) { testIdentifier = nil }
                Button("Save", action: save).buttonStyle(.borderedProminent)
                    .keyboardShortcut(focused.wrappedValue == .key ? .defaultAction : nil)
                    .disabled(key.isEmpty || repair.endpoint == nil)
            }
            HStack(spacing: 6) {
                Button("Test") { testIdentifier = UUID() }
                    .disabled((!saved && repair.provider != .custom) || repair.endpoint == nil || modelID == nil
                              || !draft.isEmpty || testIdentifier != nil || catalogs.status == .unreadableKey)
                Button("Remove…") { confirmsRemoval = true }.disabled(!saved && catalogs.status != .unreadableKey)
                Text(testIdentifier != nil ? "Testing connection…" : (persistentError ?? feedback))
                    .font(.caption).foregroundStyle(persistentError == nil ? feedbackColor : .red)
                    .frame(minHeight: 16).accessibilityAddTraits(.updatesFrequently)
            }
        } }
        .alert("Remove the saved API key?", isPresented: $confirmsRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive, action: remove)
        } message: {
            Text("Local Dictation will need a new key to use \(repair.provider == .custom ? "this custom provider" : repair.provider.displayName).")
        }
        .onChange(of: modelID) { testIdentifier = nil; feedback = "" }
        .onDisappear { draft = ""; testIdentifier = nil }
        .task(id: testIdentifier) {
            guard let id = testIdentifier, let endpoint = repair.endpoint, let modelID else { return }
            let snapshot = repair
            let client = CloudRepairClient(endpoint: endpoint, modelID: modelID, secrets: catalogs.secrets, session: catalogs.session,
                maySend: { @MainActor in settings.configuration.textRepair == snapshot && snapshot.mode == .cloud })
            do {
                try await client.testConnection()
                guard testIdentifier == id, !Task.isCancelled else { return }
                catalogs.record(nil, for: snapshot, in: settings, test: true)
                feedback = "Connection successful."
                feedbackColor = .green
            } catch {
                guard testIdentifier == id, !Task.isCancelled else { return }
                catalogs.record(error as? TranscriptRepairFailure ?? .provider, for: snapshot, in: settings, test: true)
                feedbackColor = .red
                feedback = (error as? TranscriptRepairFailure) == .http(429) ? "Provider rate limit reached. Try again later."
                    : (snapshot.provider == .custom ? "Connection failed. Check the URL and network." : "Connection failed. Check the key and network.")
            }
            testIdentifier = nil
        }
    }

    private func save() {
        guard !key.isEmpty, let account = endpoint?.account, repair.endpoint == endpoint, repair.mode == .cloud else { return }
        testIdentifier = nil
        do {
            try catalogs.secrets.save(key, for: account)
            draft = ""
            catalogs.clearFailures()
            catalogs.load(settings, force: true)
            feedback = catalogs.location == .deviceFile ? "Saved on this Mac" : "Saved in Keychain"
            feedbackColor = .secondary
        } catch { feedback = "Couldn’t save the key."; feedbackColor = .red }
    }

    private func remove() {
        guard let account = endpoint?.account, repair.endpoint == endpoint, repair.mode == .cloud else { return }
        testIdentifier = nil
        do {
            try catalogs.secrets.remove(for: account)
            catalogs.removeCatalog(for: account)
            draft = ""
            feedback = "Key removed."
            feedbackColor = .secondary
        } catch { feedback = "Couldn’t remove the key."; feedbackColor = .red }
    }
}
