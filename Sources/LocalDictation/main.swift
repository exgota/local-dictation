import AppKit
import AVFoundation
import Combine
import DictationCore
import DictationEngine
import MoonRendering
import Sparkle
import SwiftUI

@MainActor final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, @MainActor SPUStandardUserDriverDelegate {
    private let settings = DictationSettings()
    private let permissions = PermissionMonitor()
    private lazy var model = ModelController(computeTarget: settings.configuration.computeTarget)
    private lazy var controller = DictationController(settings: settings, permissions: permissions, model: model)
    private lazy var context = SettingsContext(settings: settings, permissions: permissions, model: model, controller: controller)
    private lazy var settingsWindow = SettingsWindowController(context: context, checkForUpdates: { [weak self] in self?.checkForUpdates() }, showHistory: { [weak self] in self?.showHistory() }, showReleaseNotes: { [weak self] in self?.showReleaseNotes() })
    private lazy var historyWindow = HistoryWindowController(pipeline: controller.pipeline)
    private lazy var releaseNotesWindow = ReleaseNotesWindowController(openSettings: { [weak self] in self?.showSettings() })
    private let onboarding = OnboardingWindowController()
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var menuIsOpen = false
    private var subscriptions: Set<AnyCancellable> = []
    /// Keeps App Nap from delaying hotkey handling. Idle system sleep stays allowed; plain `.userInitiated` would
    /// keep the Mac awake for as long as the app runs.
    private var appNapActivity: NSObjectProtocol?
    private var commandServer: CommandServer?
    private var updaterController: SPUStandardUpdaterController?
    private var hasPendingUpdate: Bool { settings.pendingUpdateVersion != nil }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The main menu exists before any window, including the Move alert, so the menu bar works in every window.
        ApplicationPresence.installMainMenu(showSettings: #selector(showSettings), target: self)
        // Diagnostics and command requests exit before this point, so they never relocate the app.
        if ApplicationRelocation.relaunchIfNeeded() { exit(0) }
        // Complete library loading, pipeline creation and the warm-up draw before any moon window can appear.
        if case .failure(let error) = MoonRenderer.shared {
            dictationLog.error("Moon renderer could not start: \(error.localizedDescription)")
        }
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Global dictation hotkeys")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        menu.delegate = self
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        controller.onRequiresAttention = { [weak self] in self?.showOnboarding() }
        // Switching the microphone on in System Settings after a denial reaches only a new process. macOS offers
        // Quit & Reopen for that; if the person chooses Later and comes back, the app reopens itself then.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.permissions.microphoneAllowedInNewProcess == true { ApplicationRelocation.relaunchCurrentApplication() }
            }
        }
        Publishers.Merge4(
            controller.$phase.map { _ in () }, controller.$isPaused.map { _ in () },
            permissions.objectWillChange.map { _ in () }, model.$state.map { _ in () }
        )
        .merge(with: controller.objectWillChange.map { _ in () })
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.updateIcon() }
        .store(in: &subscriptions)
        updateIcon()
        // The menu names the app that holds secure input, so it follows a change while it is open.
        controller.secureInput.$holder.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in if let self, menuIsOpen { menuNeedsUpdate(menu) } }
            .store(in: &subscriptions)
        settings.$saveFailure.removeDuplicates().compactMap { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.presentSaveFailure() }
            .store(in: &subscriptions)
        let pipeline = controller.pipeline
        Task { await pipeline.refreshStoredHistory() }
        // App rows in Settings need Launch Services lookups and decoded icons, about 200 ms the first time. Prepare them
        // in the background so the Text and AI panes open without that wait.
        ApplicationDirectory.shared.prepare(AppExceptionEntry.listedIdentifiers(
            for: settings.configuration.profiles, excludedApplications: settings.configuration.textRepair.excludedApplications))

        commandServer = CommandServer { [weak self] command in self?.handle(command) ?? "" }
        do {
            try commandServer?.start()
        } catch {
            dictationLog.error("command channel could not start: \(error.localizedDescription)")
        }

        // Setup comes first. An upgrade that opens it shows the release notes at a later launch instead.
        if iconState.opensSetup { showOnboarding() }
        else if ReleaseNotesAnnouncement().isDue { showReleaseNotes() }
        ApplicationPresence.shared.returnToMenuBarWithoutWindows()
        InstallationCheck.current().recordLaunch()
        // Source builds remain usable before the release signing key is configured.
        if let publicKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
           Data(base64Encoded: publicKey)?.count == 32 {
            UserNotifications.configureUpdateAction { [weak self] in self?.checkForUpdates() }
            updaterController = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: nil, userDriverDelegate: self)
            do { try updaterController?.updater.start() }
            catch { dictationLog.error("Update checks could not start: \(error.localizedDescription)") }
        }
    }

    /// True when a permission is not granted, the event tap is not installed, or the model is not installed or has
    /// failed.
    private var needsSetup: Bool {
        if !permissions.allGranted || !controller.hotkeysInstalled { return true }
        switch model.state {
        case .notInstalled, .failed: return true
        case .installing, .loading, .ready: return false
        }
    }

    private var iconState: StatusItemIcon {
        StatusItemIcon(needsSetup: needsSetup, secureInputBlocked: controller.secureInput.holder != nil)
    }

    private func updateIcon() {
        let state = iconState
        statusItem.button?.image = state.image
        statusItem.button?.toolTip = controller.secureInput.holder?.statusDetail ?? "Local Dictation"
    }

    /// Setup errors open setup; secure input and ordinary states open the menu.
    @objc private func statusItemClicked() {
        if iconState.opensSetup {
            showOnboarding()
            return
        }
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    /// Runs a command from a second launch or the command line. Returns the reply sent back to the sender.
    private func handle(_ command: CommandChannel.Command) -> String {
        dictationLog.notice("command received: \(command.rawValue)")
        switch command {
        case .showSettings: needsSetup ? showOnboarding() : showSettings()
        case .showSetup: showOnboarding()
        case .toggleTranscription: controller.toggle()
        case .cancel: controller.cancel(playCue: true)
        case .report:
            let runtime = DoctorReport.RuntimeState(
                microphoneGranted: permissions.microphoneGranted, accessibilityGranted: permissions.accessibilityGranted,
                tapHealth: controller.eventTap.health, modelState: model.statusDescription, modelReady: model.isReady,
                trigger: settings.configuration.trigger, inputDeviceIdentifier: settings.configuration.inputDeviceIdentifier)
            let report = DoctorReport.collect(runtime: runtime, configuration: settings.configuration)
            return (try? JSONEncoder().encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        return "ok"
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if ApplicationPresence.reopeningItself { return false }
        needsSetup ? showOnboarding() : showSettings()
        return true
    }

    func menuWillOpen(_ menu: NSMenu) { menuIsOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        StatusMenu.populate(menu, state: StatusMenu.State(
            recording: controller.phase == .recording, trigger: settings.configuration.trigger,
            pasteChord: settings.configuration.repasteChord, pauseChord: settings.configuration.pauseChord,
            offersEditSelection: settings.configuration.permitsSelectionEditing(availability: FoundationModelsRepairer.availability),
            editShortcut: settings.configuration.editShortcut,
            canPaste: controller.lastTranscript != nil, showsHistory: settings.configuration.keepsHistory || controller.pipeline.hasStoredHistory,
            paused: controller.isPaused, secureInput: controller.secureInput.holder, failure: controller.lastMessage,
            hasPendingUpdate: hasPendingUpdate), target: self)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate, !hasPendingUpdate else { return }
        settings.pendingUpdateVersion = update.displayVersionString
        if menuIsOpen { menuNeedsUpdate(menu) }
        UserNotifications.postUpdateAvailable(displayVersion: update.displayVersionString)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        removeUpdateReminders()
    }

    func standardUserDriverWillFinishUpdateSession() {
        removeUpdateReminders()
    }

    private func removeUpdateReminders() {
        settings.pendingUpdateVersion = nil
        if menuIsOpen { menuNeedsUpdate(menu) }
        UserNotifications.removeUpdateAvailable()
    }

    @objc func checkForUpdates() { updaterController?.checkForUpdates(nil) }

    @objc func toggleDictation() { controller.toggle() }
    @objc func toggleEditSelection() { controller.toggleEditSelection() }
    @objc func repasteLastTranscript() { controller.repasteLastTranscript() }
    @objc func togglePause() { controller.togglePause() }

    @objc func showSettings() {
        settingsWindow.show()
    }

    @objc func showHistory() { historyWindow.show() }

    private func showReleaseNotes() {
        releaseNotesWindow.show()
        ReleaseNotesAnnouncement().markShown()
    }

    /// A change that could not be written stays in effect until the app quits. Try Again writes it again; a repeated
    /// failure shows the alert again.
    private func presentSaveFailure() {
        guard settings.saveFailure != nil else { return }
        let alert = SettingsWindowController.makeSaveFailureAlert()
        let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            settings.retrySave()
            // The alert's own panel is still key while this handler runs, so the repeat waits for the next turn of
            // the run loop, when the window underneath is key again.
            if settings.saveFailure != nil { DispatchQueue.main.async { self.presentSaveFailure() } }
        }
        if let window = NSApp.keyWindow, !(window is NSPanel), window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: respond)
        } else {
            NSApp.activate()
            respond(alert.runModal())
        }
    }

    private func showOnboarding() {
        onboarding.show(context: context)
    }
}

let commandLineArguments = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }
#if MOON_DIAGNOSTICS
// A Finder launch or malformed invocation of the disposable bundle must never start the regular application.
if Bundle.main.bundleIdentifier == LiveGUIVerification.bundleIdentifier {
    guard commandLineArguments.count == 2, ["--verify-live-gui", "--verify-screen-name"].contains(commandLineArguments[0]) else { exit(64) }
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    Task { @MainActor in
        exit(await LiveGUIVerification.run(directory: URL(fileURLWithPath: commandLineArguments[1], isDirectory: true),
                                           screenNameOnly: commandLineArguments[0] == "--verify-screen-name"))
    }
    application.run()
    exit(1)
}
if commandLineArguments.first == "--verify-speech-features", commandLineArguments.count == 4 {
    Task { @MainActor in
        do {
            let paths = commandLineArguments.dropFirst().map { URL(fileURLWithPath: $0) }
            try await SpeechFeatureDiagnostics.run(directory: paths[0], models: paths[1], vocabularyModel: paths[2])
            exit(0)
        } catch { print("Speech fixture failed: \(error)"); exit(1) }
    }
    dispatchMain()
}
#endif
#if DEBUG || MOON_DIAGNOSTICS
if ["--render-menu", "--render-move-alert", "--render-download", "--render-setup-objects", "--render-release-notes",
    "--render-tab-icons"].contains(commandLineArguments.first ?? ""), commandLineArguments.count == 2 {
    MainActor.assumeIsolated {
        do {
            let directory = URL(fileURLWithPath: commandLineArguments[1])
            switch commandLineArguments[0] {
            case "--render-menu": try InterfaceDiagnostics.renderMenu(directory: directory)
            case "--render-move-alert": try InterfaceDiagnostics.renderMoveAlert(directory: directory)
            case "--render-setup-objects": try MotionDiagnostics.renderSetupObjects(directory: directory)
            case "--render-release-notes": try InterfaceDiagnostics.renderReleaseNotes(directory: directory)
            case "--render-tab-icons": try InterfaceDiagnostics.renderTabIcons(directory: directory)
            default: try SetupDiagnostics.renderDownload(directory: directory)
            }
        } catch { print("Interface render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if ["--render-setup-shadow", "--render-pill-entrance", "--render-park-release", "--render-park-miss", "--render-park-warning"].contains(commandLineArguments.first ?? ""), commandLineArguments.count == 2 {
    MainActor.assumeIsolated {
        do {
            let directory = URL(fileURLWithPath: commandLineArguments[1])
            if commandLineArguments[0] == "--render-setup-shadow" { try MotionDiagnostics.renderShadow(directory: directory) }
            else if commandLineArguments[0] == "--render-park-miss" { try MotionDiagnostics.renderParkMiss(directory: directory) }
            else if commandLineArguments[0] == "--render-park-warning" { try MotionDiagnostics.renderParkWarning(directory: directory) }
            else if commandLineArguments[0] == "--render-park-release" { try MotionDiagnostics.renderParkRelease(directory: directory) }
            else { try MotionDiagnostics.renderEntrance(directory: directory) }
        } catch { print("Motion render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments.first == "--render-setup", commandLineArguments.count == 2 {
    MainActor.assumeIsolated {
        do { try SetupDiagnostics.render(directory: URL(fileURLWithPath: commandLineArguments[1])) }
        catch { print("Setup render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments == ["--measure-moon-startup"] {
    MainActor.assumeIsolated {
        do { try MoonDiagnostics.measureStartup() }
        catch { print("Moon startup measurement failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments.first == "--render-park-parity", commandLineArguments.count == 3 {
    MainActor.assumeIsolated {
        do {
            try MoonDiagnostics.renderPark(states: URL(fileURLWithPath: commandLineArguments[1]), directory: URL(fileURLWithPath: commandLineArguments[2]))
        }
        catch { print("Park render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments.first == "--render-park-sequence", commandLineArguments.count == 3 {
    MainActor.assumeIsolated {
        do {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            let display = HeadsUpDisplayController()
            try MoonDiagnostics.renderPark(states: URL(fileURLWithPath: commandLineArguments[1]),
                directory: URL(fileURLWithPath: commandLineArguments[2]), composite: display.captureCoin)
        } catch { print("Park sequence render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments.first == "--preview-settings", commandLineArguments.count == 2 {
    MainActor.assumeIsolated {
        do { try SettingsPreview.run(fixture: commandLineArguments[1]) }
        catch { print("Settings preview failed: \(error)"); exit(1) }
    }
    exit(0)
}
if ["--render-interface", "--render-settings"].contains(commandLineArguments.first ?? ""), commandLineArguments.count == 2 {
    MainActor.assumeIsolated {
        do { try InterfaceDiagnostics.render(directory: URL(fileURLWithPath: commandLineArguments[1]), settingsOnly: commandLineArguments.first == "--render-settings") }
        catch { print("Interface render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments.first == "--observe-corrections", commandLineArguments.count == 2 {
    MainActor.assumeIsolated { CorrectionLearningDiagnostics.run(directory: URL(fileURLWithPath: commandLineArguments[1])) }
}
if commandLineArguments == ["--benchmark-moon"] {
    MainActor.assumeIsolated {
        do { try MoonDiagnostics.benchmark() }
        catch { print("Moon benchmark failed: \(error)"); exit(1) }
    }
    exit(0)
}
if ["--render-moon-parity", "--render-moon-tones"].contains(commandLineArguments.first ?? ""), commandLineArguments.count == 3 {
    MainActor.assumeIsolated {
        do {
            try MoonDiagnostics.render(states: URL(fileURLWithPath: commandLineArguments[1]),
                                       directory: URL(fileURLWithPath: commandLineArguments[2]),
                                       capturesTone: commandLineArguments.first == "--render-moon-tones")
        } catch { print("Moon render failed: \(error)"); exit(1) }
    }
    exit(0)
}
if commandLineArguments.first == "--generate-application-icon", commandLineArguments.count == 2 {
    MainActor.assumeIsolated {
        do { try MoonDiagnostics.generateIcon(directory: URL(fileURLWithPath: commandLineArguments[1])) }
        catch { print("Icon generation failed: \(error)"); exit(1) }
    }
    exit(0)
}
#endif
// A fresh process reads the current microphone permission; the running app's answer stays cached after a denial.
if commandLineArguments == [PermissionMonitor.microphoneAuthorizationArgument] {
    print(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized ? "authorized" : "not authorized")
    exit(0)
}
if let first = commandLineArguments.first, first.hasPrefix("--") {
    Task { @MainActor in exit(await CommandLineInterface.run(commandLineArguments)) }
    dispatchMain()
}

// Single instance: a second launch asks the running one to show Settings, then exits.
if CommandChannel.runningInstance != nil {
    _ = CommandChannel.send(.showSettings)
    exit(0)
}

CrashReporter.install()
MainActor.assumeIsolated {
    // Before the delegate's settings create settings.json, whose presence tells an upgrade from a fresh install.
    ReleaseNotesAnnouncement().recordFirstLaunch(
        settingsFileExists: FileManager.default.fileExists(atPath: ApplicationFiles.configurationURL.path))
    let application = NSApplication.shared
    let delegate = ApplicationDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
