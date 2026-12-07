import Foundation
import ServiceManagement

/// Whether macOS opens Local Dictation at login, through `SMAppService.mainApp`. Reading the status asks the background
/// task service over XPC, so it runs off the main thread and Settings shows the last answer until the new one arrives.
@MainActor final class OpenAtLoginController: ObservableObject {
    static let shared = OpenAtLoginController()
    @Published private(set) var isEnabled = false
    private var refreshTask: Task<Void, Never>?

    private init() { refresh() }

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            let status = await Task.detached(priority: .userInitiated) { SMAppService.mainApp.status }.value
            guard !Task.isCancelled else { return }
            let enabled = status == .enabled
            if isEnabled != enabled { isEnabled = enabled }
        }
    }

    /// Registers or unregisters the app, then reads the status again: macOS can hold a registration for approval.
    func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            isEnabled = enabled
        } catch { dictationLog.error("Open at login could not be changed: \(error.localizedDescription)") }
        refresh()
    }
}
