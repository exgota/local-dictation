import AppKit
import Combine

@MainActor struct SettingsContext {
    let settings: DictationSettings
    let permissions: PermissionMonitor
    let model: ModelController
    let controller: DictationController
}

@MainActor final class SettingsWindowController: NSWindowController {
    private let presentation: SettingsPresentation
    private var observations = Set<AnyCancellable>()
    private var functionKeyConflict = false

    init(context: SettingsContext, checkForUpdates: @escaping () -> Void, showHistory: @escaping () -> Void,
         showReleaseNotes: @escaping () -> Void) {
        let permissions = context.permissions, model = context.model, controller = context.controller
        presentation = SettingsPresentation(settings: context.settings, actions: SettingsActions(
            showHistory: showHistory,
            suspendShortcuts: { controller.setHotkeysSuspended($0, for: .shortcutCapture) },
            previewSound: { controller.playStartCuePreview() },
            openPermission: { permissions.openSystemSettings(anchor: $0) },
            download: { model.install() }, cancelDownload: { model.cancelInstallation() },
            downloadVocabulary: { model.installVocabularyModel() }, cancelVocabularyDownload: { model.cancelVocabularyInstallation() },
            checkForUpdates: checkForUpdates, showReleaseNotes: showReleaseNotes))
        let window = Self.makeWindow(SettingsTabViewController(presentation: presentation))
        window.setFrameAutosaveName("Settings")
        super.init(window: window)
        Publishers.Merge(permissions.objectWillChange, model.objectWillChange).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateNotices(context) }.store(in: &observations)
        controller.pipeline.$hasStoredHistory.removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] in self?.presentation.hasStoredHistory = $0 }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.refresh(context) }.store(in: &observations)
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: window)
            .sink { [weak self] _ in self?.refresh(context) }.store(in: &observations)
        refresh(context)
    }

    static func makeWindow(_ content: NSViewController) -> NSWindow {
        let window = NSWindow(contentViewController: content)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        if let tabs = content as? SettingsTabViewController { window.toolbar = tabs.toolbar }
        return window
    }

    /// Reports a change that could not be written to `settings.json`, in terms of what happens to it. The system's
    /// reason goes to the log. The first button writes it again.
    static func makeSaveFailureAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Your Change Wasn’t Saved"
        alert.informativeText = "It works for now, but it will be undone when Local Dictation quits. Make sure your Mac has free space, then try again."
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "OK")
        return alert
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show() {
        if window?.isVisible != true, let window {
            let frame = NSScreen.screenWithMouse().visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2,
                                          y: max(frame.minY, frame.maxY - window.frame.height - 120)))
        }
        showWindow(nil)
        if let window { ApplicationPresence.shared.bringToFront(window) }
    }

    private func updateNotices(_ context: SettingsContext) {
        let notices = SettingsNotices(accessibilityOff: !context.permissions.accessibilityGranted,
                                      microphoneOff: !context.permissions.microphoneGranted,
                                      model: context.model.state, vocabularyModel: context.model.vocabularyModelState,
                                      functionKeyConflict: functionKeyConflict)
        if presentation.notices != notices { presentation.notices = notices }
    }

    private func refresh(_ context: SettingsContext) {
        let availability = FoundationModelsRepairer.availability
        if presentation.availability != availability { presentation.availability = availability }
        let usage = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? NSNumber
        functionKeyConflict = (usage?.intValue ?? 0) != 0
        updateNotices(context)
        OpenAtLoginController.shared.refresh()
        context.settings.modelCatalogs.refresh(context.settings)
        let pipeline = context.controller.pipeline
        Task { await pipeline.refreshStoredHistory() }
    }
}
