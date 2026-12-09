import AppKit
import Combine
import DictationCore
import DictationEngine
import TextProcessing
import os


/// Orchestrates dictations: trigger → capture → transcription → insertion into the original target. One dictation
/// records at a time, and a new one can start while earlier ones are still transcribing.
@MainActor final class DictationController: ObservableObject {
    /// `recording` while a dictation records, even if earlier ones are still transcribing.
    enum Phase: Equatable { case idle, recording, transcribing }
    /// How the current recording was started, which decides what ends it.
    enum Trigger { case hold, toggle, locked }

    @Published private(set) var phase: Phase = .idle { didSet { publishTapState() } }
    /// The latest transcript, kept in memory only until another usable transcript replaces it or the app quits, so a failed paste
    /// is recoverable.
    @Published private(set) var lastTranscript: String?
    /// Why the latest dictation, edit or send did not happen, for the menu to show. A new recording and a
    /// cancellation clear it. A stray tap of the trigger, a cancellation and a miss the parked moon shows never set it.
    @Published private(set) var lastMessage: String?
    /// Pause-all: the trigger and re-paste hotkeys do nothing until resumed.
    @Published private(set) var isPaused = false { didSet { publishTapState() } }
    enum HotkeySuspensionReason: Hashable { case shortcutCapture }
    private var hotkeySuspensionReasons: Set<HotkeySuspensionReason> = [] { didSet { publishTapState() } }

    func setHotkeysSuspended(_ suspended: Bool, for reason: HotkeySuspensionReason) {
        if suspended {
            cancelModifierEdit()
            hotkeys.resetKeyPresses()
            hotkeySuspensionReasons.insert(reason)
        } else { hotkeySuspensionReasons.remove(reason) }
    }

    let settings: DictationSettings
    let permissions: PermissionMonitor
    let model: ModelController
    let secureInput = SecureInputMonitor()
    let eventTap = HotkeyEventTap()
    private var hotkeys: HotkeyStateMachine
    private let recorder = AudioRecorder()
    private let headsUpDisplay = HeadsUpDisplayController()
    private let cues = CuePlayer()
    lazy var pipeline = TranscriptPipeline(settings: settings)
    private lazy var correctionObserver = CorrectionObserver { [weak self] conclusion, source in
        self?.pipeline.learnCorrections(
            from: conclusion.edit, keptPassage: conclusion.keptPassage, applicationName: source.applicationName,
            bundleIdentifier: source.bundleIdentifier, boostedReplacements: source.boostedReplacements)
    }

    /// The dictation being recorded.
    private struct Recording {
        let identifier: UUID
        let startedAt = monotonicSeconds()
        // Chromium can expose a field later. Only a field known at recording start is safe to submit.
        let hadFocusedFieldAtStart: Bool
        var trigger: Trigger
        var target: InsertionTarget?
        var modelPermission: TranscriptRepairPermission
        let streaming: RecordingTranscription
        /// Set for an Edit Mode recording: the speech is an instruction for this selection, not text to insert.
        var edit: CapturedSelection? = nil
        var modelPurpose: TextModelPurpose { edit == nil ? .repair : .selectionEdit }
    }

    /// A dictation that stopped recording and has not finished transcribing and inserting.
    private struct Delivery {
        let stoppedAt = monotonicSeconds()
        let appearance: HeadsUpDisplayController.StoppedAppearance?
        let task: Task<Void, Never>
        let streaming: RecordingTranscription
        let lifecycle: DeliveryLifecycle
        let target: InsertionTarget?
        let clipboardChangeCount: Int
        var isPolishing = false
        var result: StreamingTranscriptionResult?
        let hadFocusedFieldAtStart: Bool
        var escapeGeneration: UInt64
        var submissionChord: KeyChord?
        var isEdit = false
        var isEditing = false
        /// A Command-Return can follow this dictation's text into its application.
        var acceptsSubmission = false
    }

    private var recording: Recording?
    /// A delivery is removed when it finishes or is cancelled, so its task checks membership after every suspension.
    private var deliveries: [UUID: Delivery] = [:]
    /// Each delivery waits for the previous one before inserting, so transcripts land in the order they were spoken.
    private var latestDelivery: DeliveryLifecycle?
    private var subscriptions: Set<AnyCancellable> = []
    private var hotkeyInstallTimer: Timer?
    private var deadlineTimer: Timer?
    private var microphoneSilence: MicrophoneSilenceMonitor?
    private var microphoneSilenceTimer: Timer?
    private var isShowingSilentMicrophone = false
    private var briefDisplayIdentifier: UUID?
    /// The selection being read after the Edit shortcut, before its recording starts.
    private var editCapture: Task<Void, Never>?
    private var modifierEditStarted = false
    private lazy var selectionEditing = SelectionEditService(settings: settings)

    var onRequiresAttention: () -> Void = {}

    /// Recordings shorter than this hold no word and are discarded, so a stray tap of the trigger does nothing.
    nonisolated static let minimumRecordingDuration: TimeInterval = 0.3

    init(settings: DictationSettings, permissions: PermissionMonitor, model: ModelController) {
        self.settings = settings
        self.permissions = permissions
        self.model = model
        hotkeys = HotkeyStateMachine(configuration: settings.configuration.hotkeyConfiguration)

        headsUpDisplay.onParkVisibilityChanged = { [weak self] in self?.publishTapState() }
        eventTap.onEvent = { [weak self] event in self?.handle(event) }
        eventTap.sharedState.publish(configuration: settings.configuration.hotkeyConfiguration)
        recorder.onLevel = { [weak self] level in
            self?.headsUpDisplay.setLevel(level.voice)
            self?.microphoneSilence?.receive(decibels: level.input, at: monotonicSeconds())
        }
        recorder.onMaximumDurationReached = { [weak self] in self?.maximumDurationReached() }
        recorder.onCaptureInterrupted = { [weak self] error in self?.finishRecording(interruption: error) }

        model.$state.combineLatest(settings.$configuration)
            .map { state, configuration in
                state == .ready && !configuration.modelProcessingRestricted && configuration.textRepair.mode == .appleIntelligence
            }
            .removeDuplicates()
            .filter { $0 }
            .sink { _ in Task(priority: .utility) { await HexCleanupRuntime.shared.warmup() } }
            .store(in: &subscriptions)

        settings.$configuration
            .map(\.hotkeyConfiguration)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] configuration in
                guard let self else { return }
                if self.hotkeys.configuration.editModifierChord != configuration.editModifierChord { self.cancelModifierEdit() }
                self.hotkeys.configuration = configuration
                self.eventTap.sharedState.publish(configuration: configuration)
            }
            .store(in: &subscriptions)
        settings.$configuration.dropFirst().sink { [weak self] configuration in
            guard let self, let recording = self.recording else { return }
            let ceiling = TranscriptRepairPermission.consent(for: recording.target, configuration: configuration,
                                                             purpose: recording.modelPurpose)
            self.recording?.modelPermission = recording.modelPermission.intersection(with: ceiling)
        }.store(in: &subscriptions)
        settings.$configuration.map { $0.correctionLearning.isEnabled && $0.vocabularyCorrectionsEnabled }
            .removeDuplicates().dropFirst()
            .sink { [weak self] isLearning in if !isLearning { self?.correctionObserver.cancel() } }.store(in: &subscriptions)
        settings.$configuration.map(\.computeTarget).removeDuplicates().dropFirst()
            .sink { [weak model] in model?.setComputeTarget($0) }.store(in: &subscriptions)
        model.$state.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.modelReadinessChanged()
        }.store(in: &subscriptions)
        secureInput.$holder.sink { [weak self] holder in self?.secureInputChanged(holder) }.store(in: &subscriptions)
        installHotkeysWhenPermitted()
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.didActivateApplicationNotification).map { _ in () }.prepend(())
            .combineLatest(settings.$configuration, permissions.$accessibilityGranted)
            .receive(on: RunLoop.main)
            .sink { _, configuration, granted in
                guard granted, let active = NSWorkspace.shared.frontmostApplication else { return }
                ContextVocabularyHarvester.prepareAccessibility(processIdentifier: active.processIdentifier,
                                                                bundleIdentifier: active.bundleIdentifier,
                                                                configuration: configuration)
            }.store(in: &subscriptions)
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishTapState() }
        }
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.correctionObserver.cancel()
                if self.phase == .recording { self.finishRecording() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.correctionObserver.cancel() }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reinstallHotkeysAfterWake()
                self.recorder.restartAfterWake()
            }
        }
    }

    var hotkeysInstalled: Bool { eventTap.health.isInstalled }

    private func installHotkeysWhenPermitted() {
        if eventTap.install() { return }
        hotkeyInstallTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                if self.eventTap.install() {
                    self.hotkeyInstallTimer?.invalidate()
                    dictationLog.notice("event tap installed")
                    self.objectWillChange.send()
                }
            }
        }
    }

    private func reinstallHotkeysAfterWake() {
        cancelModifierEdit()
        hotkeys.resetKeyPresses()
        if eventTap.health.isInstalled {
            dictationLog.notice("event tap reinstalled after wake: \(self.eventTap.reinstall())")
        }
    }

    private func publishTapState() {
        eventTap.sharedState.publish(
            dictationActive: phase != .idle || headsUpDisplay.isParked, paused: isPaused,
            suspended: !hotkeySuspensionReasons.isEmpty,
            normalRecording: recording != nil && recording?.edit == nil,
            holdsSubmission: recording == nil && SubmissionHold.holdsCommandReturn(
                among: pendingDictations, frontmostProcessIdentifier: NSWorkspace.shared.frontmostApplication?.processIdentifier))
        hotkeys.isPaused = isPaused || !hotkeySuspensionReasons.isEmpty
    }

    private var pendingDictations: [SubmissionHold.PendingDictation] {
        deliveries.map { identifier, delivery in
            .init(identifier: identifier, stoppedAt: delivery.stoppedAt,
                  processIdentifier: delivery.acceptsSubmission ? delivery.target?.processIdentifier : nil,
                  isRetained: delivery.streaming.state == .retained, requiresRecovery: delivery.streaming.requiresRecovery)
        }
    }

    // MARK: Hotkey events

    private func handle(_ event: TappedKeyEvent) {
        switch event.kind {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            dictationLog.error("event tap disabled by \(event.kind == .tapDisabledByTimeout ? "timeout" : "user input"); re-enabled")
            objectWillChange.send()
            return
        default:
            break
        }
        if event.kind == .keyDown, !event.wasSwallowed { correctionObserver.keyDown(event) }
        guard hotkeySuspensionReasons.isEmpty else { return }
        if event.kind == .keyDown && !event.isRepeat {
            if event.keyCode == VirtualKey.escape && headsUpDisplay.isParked { headsUpDisplay.dismissPark() }
        }
        if event.capturedSubmission {
            // A recording that began after the key press, or an edit, is not what it was meant to send.
            guard !isPaused, settings.configuration.hotkeyConfiguration.stopAndSubmitOnCommandReturn,
                  recording?.edit == nil, event.time >= recording?.startedAt ?? 0 else { return }
        }
        guard let input = event.hotkeyInput else { return }
        for action in hotkeys.handle(input) { perform(action) }
    }

    private func perform(_ action: HotkeyAction) {
        switch action {
        case .toggle:
            toggle()
        case .holdBegan:
            begin(.hold)
        case .holdEnded:
            guard recording?.trigger == .hold else { return }
            if recorder.elapsed < Self.minimumRecordingDuration { cancel(playCue: true) } else { finishRecording() }
        case .holdInterrupted:
            // Another key joined the held trigger: a keyboard chord, never a dictation.
            guard recording?.trigger == .hold else { return }
            cancel(playCue: false)
        case .lockBegan:
            if recording?.trigger == .hold { recording?.trigger = .locked } else if recording == nil { begin(.locked) }
        case .lockEnded:
            if recording != nil { finishRecording() }
        case .stopAndSubmit(let chord):
            if recording != nil { finishRecording(submissionChord: chord) } else { submitAfterPendingDelivery(chord) }
        case .escapePressed:
            // Escape also disarms an older delivery if a newer recording currently owns the microphone.
            for identifier in deliveries.keys { deliveries[identifier]?.submissionChord = nil }
            editCapture?.cancel()
            editCapture = nil
            if phase != .idle { cancel(playCue: true) }
        case .repasteRequested:
            repasteLastTranscript()
        case .pauseToggled:
            togglePause()
        case .editRequested:
            toggleEditSelection()
        case .editHoldEnded:
            if recording?.edit != nil { finishRecording() }
        case .modifierEditBegan:
            // The second tap is committed only on release so a following keyboard shortcut cannot stop the edit.
            guard recording == nil, editCapture == nil else { return }
            beginEdit()
            modifierEditStarted = editCapture != nil
        case .modifierEditReleased(let held):
            let startedHere = modifierEditStarted
            modifierEditStarted = false
            if startedHere {
                if held {
                    if recording?.edit != nil { finishRecording() }
                    else { editCapture?.cancel(); editCapture = nil }
                }
            } else if recording != nil {
                toggleEditSelection()
            }
        case .modifierEditCancelled:
            cancelModifierEdit()
        case .scheduleDeadline(let deadline):
            deadlineTimer?.invalidate()
            deadlineTimer = Timer.scheduledTimer(withTimeInterval: max(0, deadline - monotonicSeconds()), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for action in self.hotkeys.handle(.deadlineElapsed(time: monotonicSeconds())) { self.perform(action) }
                }
            }
        }
    }

    /// A Command-Return the tap kept back for a dictation that has stopped recording. One send per dictation, however
    /// often the keys are pressed.
    private func submitAfterPendingDelivery(_ chord: KeyChord) {
        guard let recipient = SubmissionHold.recipient(among: pendingDictations) else {
            return reportFailure(FailureMessage.submissionMissed)
        }
        guard deliveries[recipient.identifier]?.submissionChord == nil else { return }
        deliveries[recipient.identifier]?.submissionChord = chord
        // An Escape from before this key press does not cancel it.
        deliveries[recipient.identifier]?.escapeGeneration = eventTap.sharedState.escapeGeneration
        dictationLog.notice("Command-Return held until the pending dictation is inserted")
    }

    /// The error sound says that something did not happen, and `lastMessage` keeps why.
    private func reportFailure(_ message: String) {
        lastMessage = message
        NSSound.beep()
    }

    private func showBriefly(_ show: () -> Void) {
        let identifier = UUID()
        briefDisplayIdentifier = identifier
        show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.briefDisplayIdentifier == identifier else { return }
            self.briefDisplayIdentifier = nil
            if self.phase == .idle { self.headsUpDisplay.hide() }
            if self.phase == .transcribing { self.headsUpDisplay.showTranscribing() }
        }
    }

    func toggle() {
        if recording != nil { finishRecording() } else { begin(.toggle) }
    }

    func togglePause() {
        modifierEditStarted = false
        editCapture?.cancel()
        editCapture = nil
        if !isPaused && phase != .idle {
            cancel(playCue: true)
            cancelDeliveries()
        }
        isPaused.toggle()
        hotkeys.resetSession()
        dictationLog.notice("hotkeys \(self.isPaused ? "paused" : "resumed")")
    }

    func repasteLastTranscript() {
        let text = lastTranscript
        let target = InsertionTarget.current()
        correctionObserver.concludeBeforeInsertion()
        let snippets = settings.configuration.voiceSnippets
        Task {
            _ = await LastTranscriptPaste.perform(text: text, target: target, snippets: snippets,
                onInserted: { self.headsUpDisplay.releasePark() })
        }
    }

    private func secureInputChanged(_ holder: SecureInputMonitor.Holder?) {
        if let holder {
            correctionObserver.cancel()
            recording?.modelPermission = .init()
            dictationLog.notice("secure input held by \(holder.applicationName)")
        }
        objectWillChange.send()
    }

    private func maximumDurationReached() {
        guard recording != nil else { return }
        dictationLog.notice("maximum recording duration reached")
        finishRecording()
        UserNotifications.post(
            title: "Recording stopped",
            body: "Dictation stopped after \(settings.configuration.maximumRecordingMinutes) minutes and transcribed what was recorded.")
    }

    // MARK: Session

    /// What the Edit shortcut does: starts an edit of the current selection, or finishes the instruction being recorded.
    func toggleEditSelection() {
        if let recording {
            if recording.edit != nil { return finishRecording() }
            reportFailure(FailureMessage.editDuringDictation)
        } else {
            beginEdit()
        }
    }

    private func cancelModifierEdit() {
        guard modifierEditStarted else { return }
        modifierEditStarted = false
        editCapture?.cancel()
        editCapture = nil
        if recording?.edit != nil { cancel(playCue: false) }
    }

    /// Edit Mode: reads the selection, then records the spoken instruction. Nothing is copied or recorded where Edit
    /// Mode is not allowed or no backend can run.
    private func beginEdit() {
        guard recording == nil, editCapture == nil else { return }
        guard let target = InsertionTarget.current() else { return refuseEdit(SelectionCapture.Failure.noFocusedField.message) }
        if let failure = SelectionCapture.gate(target, configuration: settings.configuration) { return refuseEdit(failure.message) }
        let ceiling = TranscriptRepairPermission.consent(for: target, configuration: settings.configuration, purpose: .selectionEdit)
        guard ceiling != .init() else { return refuseEdit(SelectionEditService.unavailableMessage) }
        editCapture = Task { [weak self] in
            guard let self else { return }
            let result = await SelectionCapture.capture(target, configuration: self.settings.configuration)
            // Whoever cancelled the capture already cleared it, and may have started another.
            guard !Task.isCancelled else { return }
            self.editCapture = nil
            guard self.recording == nil else { return }
            switch result {
            case .success(let selection):
                // A selected edit must never be read as a correction of an earlier dictation.
                self.correctionObserver.cancel()
                let permission = ceiling.intersection(with: .current(
                    for: selection.target, configuration: self.settings.configuration, purpose: .selectionEdit))
                guard permission != .init() else { return self.refuseEdit(SelectionEditService.unavailableMessage) }
                self.begin(.toggle, edit: selection, editPermission: permission)
            case .failure(let failure):
                self.refuseEdit(failure.message)
            }
        }
    }

    private func refuseEdit(_ message: String) {
        dictationLog.notice("edit refused: \(message)")
        reportFailure(message)
    }

    private func begin(_ trigger: Trigger, edit: CapturedSelection? = nil, editPermission: TranscriptRepairPermission? = nil) {
        guard recording == nil else { return }
        guard permissions.microphoneGranted, model.isReady || model.state == .loading else {
            dictationLog.notice("start refused: microphone \(self.permissions.microphoneGranted), model \(self.model.statusDescription)")
            reportFailure(permissions.microphoneGranted ? "The speech model is not ready." : "Microphone access is required.")
            onRequiresAttention()
            return
        }
        if edit == nil { correctionObserver.dictationStarted() }
        let target = edit?.target ?? InsertionTarget.current()
        let modelPermission = editPermission ?? TranscriptRepairPermission.capture(for: target, configuration: settings.configuration)
        let identifier = UUID()
        let maximumDuration = TimeInterval(settings.configuration.maximumRecordingMinutes * 60)
        let streaming = RecordingTranscription(
            maximumSamples: Int(maximumDuration) * SpeechAudioFormat.sampleRate,
            stream: makeStream(recording: identifier, target: target),
            onLimit: { [weak self] in
                Task { @MainActor in
                    guard self?.recording?.identifier == identifier else { return }
                    self?.maximumDurationReached()
                }
            })
        streaming.onModelUnavailable = { [weak self] in
            guard let self else { return }
            self.reportFailure(FailureMessage.modelUnavailable)
            self.publishTapState()
            if self.recording == nil { self.updateHeadsUpDisplay() }
        }
        do {
            try recorder.start(
                deviceIdentifier: settings.configuration.inputDeviceIdentifier,
                maximumDuration: maximumDuration,
                consumer: { samples in streaming.audio.append(samples) },
                onFirstAudio: { [weak self] in self?.microphoneDeliveredFirstAudio(recording: identifier) })
        } catch {
            streaming.cancel()
            reportFailure(error.localizedDescription)
            if (error as? AudioRecorderError)?.showsMicrophoneWarning == true {
                showBriefly { headsUpDisplay.showSilentMicrophone() }
            }
            return
        }
        briefDisplayIdentifier = nil
        recording = Recording(identifier: identifier, hadFocusedFieldAtStart: target?.focusedElement != nil,
                              trigger: trigger, target: target, modelPermission: modelPermission, streaming: streaming, edit: edit)
        dictationLog.notice("recording started (\(edit == nil ? String(describing: trigger) : "edit")) target \(target?.applicationName ?? "none")\(self.deliveries.isEmpty ? "" : ", \(self.deliveries.count) still transcribing")")
        if let target, target.focusedElement == nil, target.setupTextTarget == nil { completeTarget(target, recording: identifier) }
        lastMessage = nil
        updatePhase()
        headsUpDisplay.showListening(on: NSScreen.screenWithMouse())
        watchForSilentMicrophone()
    }

    /// The recording keeps running under the warning, and the moon returns when sound resumes.
    private func watchForSilentMicrophone() {
        microphoneSilence = MicrophoneSilenceMonitor(startTime: monotonicSeconds())
        microphoneSilenceTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let silence = self.microphoneSilence else { return }
                let isSilent = silence.isSilent(at: monotonicSeconds())
                guard isSilent != self.isShowingSilentMicrophone else { return }
                self.isShowingSilentMicrophone = isSilent
                dictationLog.notice("microphone \(isSilent ? "went silent" : "signal returned")")
                if isSilent {
                    self.headsUpDisplay.showSilentMicrophone()
                } else {
                    self.headsUpDisplay.resumeListening()
                }
            }
        }
    }

    private func stopWatchingForSilentMicrophone() {
        microphoneSilenceTimer?.invalidate()
        microphoneSilenceTimer = nil
        microphoneSilence = nil
        isShowingSilentMicrophone = false
    }

    /// The start sound plays once the microphone is live, so speech that follows the sound is recorded from its first
    /// word.
    private func microphoneDeliveredFirstAudio(recording identifier: UUID) {
        guard recording?.identifier == identifier else { return }
        cues.playStart(volume: settings.configuration.cueVolume)
    }

    /// Plays the start sound at the configured volume, so the user hears a change to the volume setting.
    func playStartCuePreview() {
        cues.playStart(volume: settings.configuration.cueVolume)
    }

    /// Stops recording and transcribes. After a capture interruption the transcript is incomplete, so it goes to the
    /// clipboard with an explanation instead of being pasted.
    func finishRecording(interruption: Error? = nil, submissionChord: KeyChord? = nil) {
        guard let recording else { return }
        if modifierEditStarted { cancelModifierEdit(); return }
        let clipboardChangeCount = NSPasteboard.general.changeCount
        let held = recorder.elapsed
        let audioSeconds = recorder.finish()
        let stopTime = Date()
        recording.streaming.stop()
        headsUpDisplay.showTranscribing(waitingForResult: recording.streaming.beganDuringLoading)
        endRecording()
        dictationLog.notice("recording stopped: \(String(format: "%.2f", audioSeconds)) s of audio")
        cues.playStop(volume: settings.configuration.cueVolume)
        let streaming = recording.streaming
        // A fraction of a second holds no word, and the model can hallucinate one from the padding.
        if held < Self.minimumRecordingDuration {
            streaming.cancel()
            updatePhase()
            // A microphone that failed right away is reported as itself. A stray tap of the trigger reports nothing.
            dictationLog.notice("completed: \(interruption?.localizedDescription ?? "The recording was too short.")")
            if let interruption { reportFailure(interruption.localizedDescription) }
            updateHeadsUpDisplay()
            return
        }
        let identifier = recording.identifier
        let target = recording.target
        let modelPermission = recording.modelPermission.intersection(with: .current(
            for: target, configuration: settings.configuration, purpose: recording.modelPurpose))
        let edit = recording.edit
        let previous = latestDelivery
        let lifecycle = DeliveryLifecycle(predecessor: previous)
        let task = Task { [weak self] in
            let result: StreamingTranscriptionResult
            do {
                result = try await streaming.finish()
            } catch {
                guard let self, self.deliveries[identifier] != nil, !Task.isCancelled else { return }
                await previous?.waitUntilFinished()
                guard self.deliveries[identifier] != nil, !Task.isCancelled else { return }
                self.finishDelivery(identifier, outcome: .refused(error.localizedDescription))
                return
            }
            guard let self, self.deliveries[identifier] != nil, !Task.isCancelled else {
                dictationLog.notice("transcription finished after cancellation; discarded")
                return
            }
            if let edit {
                self.deliveries[identifier]?.result = result
                lifecycle.armDeadline(after: SelectionEditService.timeout + DeliveryLifecycle.insertionTimeout) { [weak self] in
                    self?.deliveryTimedOut(identifier)
                }
                await previous?.waitUntilFinished()
                await self.deliverEdit(instruction: result.text, selection: edit, permission: modelPermission, delivery: identifier,
                                       isIncomplete: interruption != nil || streaming.requiresRecovery)
                return
            }
            dictationLog.notice("transcribed \(result.chunkCount) windows, \(String(format: "%.1f", result.transcribedSeconds)) s of model input from \(String(format: "%.1f", result.audioSeconds)) s recorded: \(result.text.count) characters, stop to result \(String(format: "%.3f", Date().timeIntervalSince(stopTime))) s, of which model \(String(format: "%.3f", result.processingSecondsAfterEnd)) s")
            let recognizedAt = ContinuousClock.now
            self.deliveries[identifier]?.result = result
            lifecycle.armDeadline(after: DeliveryLifecycle.insertionTimeout) { [weak self] in
                self?.deliveryTimedOut(identifier)
            }
            let recovery: DictationMiss? = interruption != nil ? .microphoneDisconnected : streaming.requiresRecovery ? .modelUnavailable : nil
            let prepared = self.pipeline.prepare(result.text, bundleIdentifier: target?.bundleIdentifier)
            async let polished = self.polish(prepared, target: target, permission: modelPermission,
                                             identifier: identifier, recovery: recovery, recognizedAt: recognizedAt)
            await previous?.waitUntilFinished()
            let finalText = await polished
            guard self.deliveries[identifier] != nil, !Task.isCancelled else { return }
            if let interruption, result.text.isEmpty {
                self.finishDelivery(identifier, outcome: .refused(interruption.localizedDescription))
                return
            }
            await self.deliver(result.text, prepared: prepared, finalText: finalText, audioSeconds: result.audioSeconds,
                               target: target, delivery: identifier, recovery: recovery,
                               clipboardChangeCount: clipboardChangeCount, boostedReplacements: result.boostedReplacements)
        }
        deliveries[identifier] = Delivery(appearance: headsUpDisplay.stoppedAppearance, task: task, streaming: streaming,
                                          lifecycle: lifecycle, target: target, clipboardChangeCount: clipboardChangeCount,
                                          hadFocusedFieldAtStart: recording.hadFocusedFieldAtStart,
                                          escapeGeneration: eventTap.sharedState.escapeGeneration, submissionChord: submissionChord,
                                          isEdit: edit != nil,
                                          acceptsSubmission: edit == nil && interruption == nil && target?.wasSecure == false
                                              && settings.configuration.profiles.profile(forBundleIdentifier: target?.bundleIdentifier).producesText)
        latestDelivery = lifecycle
        armTranscriptionDeadline(identifier)
        updatePhase()
        updateHeadsUpDisplay()
    }

    /// Bounds the transcription of a stopped recording. A recording still waiting for the speech model has no deadline:
    /// it is kept until the model arrives, the user cancels or the app quits.
    private func armTranscriptionDeadline(_ identifier: UUID) {
        guard let delivery = deliveries[identifier], !delivery.streaming.needsModel else { return }
        delivery.lifecycle.armDeadline(after: DeliveryLifecycle.transcriptionTimeout) { [weak self] in
            self?.deliveryTimedOut(identifier)
        }
    }

    /// A transcription for one recording. When the vocabulary booster is loaded, the boosting terms for `target` are
    /// gathered while the user speaks. An unknown or protected target supplies no terms.
    private func makeStream(recording identifier: UUID, target: InsertionTarget?) -> StreamingTranscription? {
        var provider: (@Sendable () async -> [String])?
        var blockList = VocabularyBoostBlockList()
        let configuration = settings.configuration
        if configuration.vocabularyBoostingEnabled, model.vocabularyBooster != nil {
            if configuration.vocabularyCorrectionsEnabled { settings.learnedCorrections.refresh() }
            let learned = configuration.vocabularyCorrectionsEnabled ? settings.learnedCorrections.corrections : LearnedCorrections()
            let manual = configuration.vocabularyCorrectionsEnabled ? pipeline.vocabulary.corrections.map(\.canonical) : []
            let request = ContextVocabularyHarvester.request(
                for: target, configuration: configuration, learned: learned, manualTerms: manual)
            provider = ContextVocabularyHarvester.provider(for: request)
            blockList = VocabularyBoostBlockList(settings.learnedCorrections.corrections.blockedBoosts.map {
                VocabularyBoostReplacement(original: $0.original, term: $0.term)
            })
        }
        return model.makeStreamingTranscription(vocabularyTermProvider: provider, vocabularyBlockList: blockList, onActivity: { [weak self] activity in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.speechActivityChanged(activity, recording: identifier) }
            }
        })
    }

    private func modelReadinessChanged() {
        var pending = deliveries.map { ($0.key, $0.value.streaming) }
        if let recording { pending.append((recording.identifier, recording.streaming)) }
        for (identifier, transcription) in pending where transcription.needsModel {
            if model.isReady, let stream = makeStream(recording: identifier, target: nil) {
                transcription.modelReady(stream)
                armTranscriptionDeadline(identifier)
            } else if case .failed = model.state { transcription.modelUnavailable() }
        }
        if model.isReady, lastMessage == FailureMessage.modelUnavailable { lastMessage = nil }
        publishTapState()
        if recording == nil { updateHeadsUpDisplay() }
    }

    /// Asks again for the focused element every 250 ms during the first 3 s of recording, for applications that build
    /// their accessibility tree only after being asked (Chrome, Electron); Chrome took over a second the first time.
    /// Only the same frontmost application is accepted, so the element found belongs to the application the dictation
    /// started in.
    private func completeTarget(_ target: InsertionTarget, recording identifier: UUID) {
        Task { [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.recording?.identifier == identifier else { return }
                if let completed = target.withFocusedElement() {
                    guard let ceiling = self.recording?.modelPermission else { return }
                    self.recording?.modelPermission = ceiling.intersection(with: .current(for: completed, configuration: self.settings.configuration))
                    self.recording?.target = completed
                    dictationLog.notice("focused element found after asking \(target.applicationName) again")
                    return
                }
            }
        }
    }

    /// Optional silence auto-stop, off by default.
    private func speechActivityChanged(_ activity: StreamingTranscription.Activity, recording identifier: UUID) {
        guard !modifierEditStarted, recording?.identifier == identifier, settings.configuration.stopsAfterSilence, activity.hasDetectedSpeech,
            activity.trailingSilence >= settings.configuration.silenceStopSeconds
        else { return }
        dictationLog.notice("silence auto-stop")
        finishRecording()
    }

    private func polish(_ prepared: TranscriptPipeline.Prepared, target: InsertionTarget?, permission: TranscriptRepairPermission,
                        identifier: UUID, recovery: DictationMiss?, recognizedAt: ContinuousClock.Instant) async -> String {
        guard recovery == nil, permission != .init(), let target, prepared.profile.producesText, !prepared.finalText.isEmpty,
              deliveries[identifier] != nil, !Task.isCancelled else { return prepared.finalText }
        // Avoid flashing the status for dictations that need no edits.
        let indicator = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(180))
            guard deliveries[identifier] != nil else { return }
            deliveries[identifier]?.isPolishing = true
            updateHeadsUpDisplay()
        }
        defer {
            indicator.cancel()
            if deliveries[identifier]?.isPolishing == true {
                deliveries[identifier]?.isPolishing = false
                updateHeadsUpDisplay()
            }
        }
        return await pipeline.repair(prepared, target: target, permission: permission, recognizedAt: recognizedAt)
    }

    /// Delivers the transcript of `delivery` into the target captured when it was recorded. After every suspension it
    /// checks that the delivery was not cancelled, so a cancelled dictation never inserts.
    private func deliver(_ rawText: String, prepared: TranscriptPipeline.Prepared, finalText text: String,
                         audioSeconds: Double, target: InsertionTarget?, delivery: UUID,
                         recovery: DictationMiss? = nil, clipboardChangeCount: Int,
                         boostedReplacements: [VocabularyBoostReplacement] = []) async {
        guard !rawText.isEmpty else {
            finishDelivery(delivery, outcome: .refused("No speech was recognized."))
            return
        }
        guard deliveries[delivery] != nil, !Task.isCancelled else { return }
        guard prepared.profile.producesText, settings.configuration.profiles.profile(forBundleIdentifier: target?.bundleIdentifier).producesText else {
            finishDelivery(delivery, outcome: .refused("Dictation is turned off in \(target?.applicationName ?? "this application")."))
            return
        }
        guard !prepared.finalText.isEmpty else {
            finishDelivery(delivery, outcome: .refused("No text remained after text processing."))
            return
        }
        if target?.wasSecure == true {
            showMiss(prepared.finalText, reason: .secureField, clipboard: .preserve, delivery: delivery)
            return
        }
        // History and transcript files are written after insertion, and never for text a password field refused.
        let record = {
            await self.pipeline.record(
                rawText: rawText, finalText: text, durationSeconds: audioSeconds, applicationName: target?.applicationName,
                bundleIdentifier: target?.bundleIdentifier, style: prepared.profile)
        }
        if let recovery {
            if let target, target.focusedElement.map({
                Accessibility.describe($0, processIdentifier: target.processIdentifier).isSecure
            }) == true {
                showMiss(text, reason: .secureField, clipboard: .preserve, delivery: delivery)
                return
            }
            lastTranscript = text
            showMiss(text, reason: recovery, clipboard: .writeIfUnchanged(changeCount: clipboardChangeCount), delivery: delivery)
            if recovery != .microphoneDisconnected { await record() }
            return
        }
        guard let target else {
            lastTranscript = text
            showMiss(text, reason: .noTextField, clipboard: .writeIfUnchanged(changeCount: clipboardChangeCount), delivery: delivery)
            await record()
            return
        }
        correctionObserver.concludeBeforeInsertion()
        var insertedText = text
        // A Command-Return can still arrive during the insertion, so note where the text will land whenever it could be sent.
        let anchor = settings.configuration.hotkeyConfiguration.stopAndSubmitOnCommandReturn
            && deliveries[delivery]?.hadFocusedFieldAtStart == true ? target.submissionAnchor() : nil
        let outcome = await TextInserter.insert(
            text, into: target, profile: prepared.profile, snippets: prepared.snippets, clipboardChangeCount: clipboardChangeCount,
            onLanded: { [weak self] in self?.deliveryLanded(delivery) }, onFormatted: { insertedText = $0 })
        guard let pending = deliveries[delivery] else { return }
        if let chord = pending.submissionChord {
            correctionObserver.cancel()
            let posted = await Self.replaySubmission(after: outcome, text: insertedText, chord: chord, target: target, anchor: anchor) {
                self.deliveries[delivery]?.submissionChord == chord && !self.isPaused
                    && self.settings.configuration.hotkeyConfiguration.stopAndSubmitOnCommandReturn
                    && self.eventTap.sharedState.escapeGeneration == pending.escapeGeneration
            }
            guard deliveries[delivery] != nil, !Task.isCancelled else { return }
            // A send still attached when the delivery finishes is reported as not sent.
            if posted { deliveries[delivery]?.submissionChord = nil }
        }
        // Finish the dictation first, then write history: the write is the last suspension and touches no session state.
        switch outcome {
        case .inserted(let method):
            finishDelivery(delivery, outcome: .inserted(application: target.applicationName, method: method, profile: prepared.profile.rawValue))
            if pending.submissionChord == nil {
                correctionObserver.follow(insertedText, in: target, configuration: settings.configuration,
                                          boostedReplacements: boostedReplacements)
            }
        case .refusedSecureField:
            showMiss(text, reason: .secureField, clipboard: .preserve, delivery: delivery)
        case .noEditableFocus:
            showMiss(text, reason: .noTextField, clipboard: .writeIfUnchanged(changeCount: clipboardChangeCount), delivery: delivery)
        case .targetChanged:
            showMiss(text, reason: .focusMoved, clipboard: .writeIfUnchanged(changeCount: clipboardChangeCount), delivery: delivery)
        case .unconfirmed(let clipboard):
            showMiss(text, reason: .unconfirmed, clipboard: clipboard, delivery: delivery)
        case .cancelled:
            finishDelivery(delivery, outcome: .cancelled)
            return
        }
        switch outcome {
        case .refusedSecureField, .cancelled:
            break
        case .inserted, .noEditableFocus, .targetChanged, .unconfirmed:
            // A short or empty recording must not erase the last usable transcript.
            lastTranscript = text
            await record()
        }
    }

    /// Keep the delivery cancellable until the editor commits the paste. Check Escape again after the
    /// cross-process field read, then post to that process without yielding the main actor.
    static func replaySubmission(after outcome: InjectionOutcome, text: String, chord: KeyChord, target: InsertionTarget,
                                 anchor: InsertionTarget.SubmissionAnchor?, settle: Duration = .milliseconds(100),
                                 post: @MainActor (KeyChord, pid_t) -> Bool = TextInserter.postCommandReturn,
                                 isPending: () -> Bool) async -> Bool {
        guard case .inserted = outcome, anchor != nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isPending() else { return false }
        do { try await Task.sleep(for: settle) } catch { return false }
        guard !Task.isCancelled, isPending(), target.confirmsInsertion(text, at: anchor), isPending() else { return false }
        return post(chord, target.processIdentifier)
    }

    /// Applies the spoken instruction to the captured selection and pastes the result over it. The replacement is
    /// pasted only if the same field still has focus with the same selection; otherwise nothing in the field changes,
    /// and the edit stays available to the paste-last-dictation shortcut.
    private func deliverEdit(instruction rawInstruction: String, selection: CapturedSelection,
                             permission: TranscriptRepairPermission, delivery: UUID, isIncomplete: Bool) async {
        guard deliveries[delivery] != nil, !Task.isCancelled else { return }
        if isIncomplete {
            finishDelivery(delivery, outcome: .refused("The edit instruction could not be transcribed."))
            return
        }
        let instruction = rawInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else {
            finishDelivery(delivery, outcome: .refused("No edit instruction was recognized."))
            return
        }
        deliveries[delivery]?.isEditing = true
        updateHeadsUpDisplay()
        let outcome = await selectionEditing.edit(.init(selection: selection.text, instruction: instruction),
                                                  target: selection.target, permission: permission)
        guard deliveries[delivery] != nil, !Task.isCancelled else { return }
        deliveries[delivery]?.isEditing = false
        let edited: String
        switch outcome {
        case .failed(let message):
            finishDelivery(delivery, outcome: .refused(message))
            return
        case .unchanged:
            finishDelivery(delivery, outcome: .refused("The selection already matches the instruction."))
            return
        case .edited(let text):
            edited = text
        }
        let target = selection.target
        // The settings or the field may have changed while the model ran.
        if let failure = SelectionCapture.gate(target, configuration: settings.configuration) {
            finishDelivery(delivery, outcome: .refused(failure.message))
            return
        }
        let pasteShortcut = settings.configuration.repasteChord?.displayName
        let replacement = await SelectionCapture.replacementVerdict(for: selection)
        guard deliveries[delivery] != nil, !Task.isCancelled else { return }
        switch replacement {
        case .proceed: break
        case .focusMoved:
            lastTranscript = edited
            finishDelivery(delivery, outcome: .refused(FailureMessage.editNotApplied("Focus moved", pasteShortcut: pasteShortcut)))
            return
        case .selectionChanged:
            lastTranscript = edited
            finishDelivery(delivery, outcome: .refused(FailureMessage.editNotApplied("The selection changed", pasteShortcut: pasteShortcut)))
            return
        }
        // Paste, never Accessibility insertion, so the application's own Undo restores the original text. The
        // correction observer is not started: the replacement is not dictated text.
        let inserted = await TextInserter.replaceSelection(edited, in: target, onLanded: { [weak self] in self?.deliveryLanded(delivery) })
        guard deliveries[delivery] != nil else { return }
        switch inserted {
        case .inserted(let method):
            finishDelivery(delivery, outcome: .inserted(application: target.applicationName, method: method, profile: "edit"))
        case .refusedSecureField:
            finishDelivery(delivery, outcome: .refused(SelectionCapture.Failure.protectedField.message))
        case .noEditableFocus, .targetChanged:
            lastTranscript = edited
            finishDelivery(delivery, outcome: .refused(FailureMessage.editNotApplied("Focus moved", pasteShortcut: pasteShortcut)))
        case .unconfirmed(let clipboard):
            lastTranscript = edited
            showMiss(edited, reason: .unconfirmed, clipboard: clipboard, delivery: delivery)
        case .cancelled:
            finishDelivery(delivery, outcome: .cancelled)
        }
    }

    private func showMiss(_ text: String, reason: DictationMiss, clipboard: ClipboardFallback, delivery: UUID) {
        guard let pending = deliveries[delivery] else { return }
        let recovery = DictationClipboardRecovery.prepare(text, reason: reason, clipboard: clipboard,
                                                          stoppedChangeCount: pending.clipboardChangeCount)
        // Freeze the visible frame before finishing delivery can redraw the ordinary stop animation.
        headsUpDisplay.showPark(reason: recovery.reason, appearance: pending.appearance, clipboardChangeCount: recovery.changeCount,
                                pasteShortcut: settings.configuration.repasteChord?.displayName)
        finishDelivery(delivery, outcome: .parked(recovery.reason))
    }

    private func deliveryTimedOut(_ identifier: UUID) {
        guard let delivery = deliveries[identifier] else { return }
        if delivery.isEdit {
            // The instruction is not text to insert, so nothing is parked on the clipboard.
            finishDelivery(identifier, outcome: .refused("The edit took too long, so nothing was replaced."))
        } else if let result = delivery.result {
            let prepared = pipeline.prepare(result.text, bundleIdentifier: delivery.target?.bundleIdentifier)
            if delivery.target?.wasSecure == true || delivery.target?.focusedElement.map({
                Accessibility.describe($0, processIdentifier: delivery.target!.processIdentifier).isSecure
            }) == true {
                showMiss("", reason: .secureField, clipboard: .preserve, delivery: identifier)
            } else if !prepared.profile.producesText {
                finishDelivery(identifier, outcome: .refused("Dictation is turned off in \(delivery.target?.applicationName ?? "this application")."))
            } else if prepared.finalText.isEmpty {
                finishDelivery(identifier, outcome: .refused("No speech was recognized."))
            } else {
                lastTranscript = prepared.finalText
                showMiss(prepared.finalText, reason: .deliveryTimedOut,
                         clipboard: .writeIfUnchanged(changeCount: delivery.clipboardChangeCount), delivery: identifier)
            }
        } else {
            showMiss("", reason: .transcriptionTimedOut, clipboard: .preserve, delivery: identifier)
        }
        delivery.task.cancel()
        delivery.streaming.cancel()
    }

    /// Text delivery does not shorten the indicator's smoke or disturb a newer recording.
    private func deliveryLanded(_ delivery: UUID) {
        guard briefDisplayIdentifier == nil, recording == nil, deliveries.count == 1, deliveries[delivery] != nil else { return }
        headsUpDisplay.hide()
    }

    private func updatePhase() {
        phase = recording != nil ? .recording : deliveries.isEmpty ? .idle : .transcribing
    }

    private func updateHeadsUpDisplay() {
        guard briefDisplayIdentifier == nil || phase == .recording else { return }
        switch phase {
        case .idle: headsUpDisplay.hide()
        case .recording: headsUpDisplay.showListening(on: NSScreen.screenWithMouse())
        case .transcribing:
            let active = deliveries.values.filter { $0.streaming.state != .retained }
            if active.contains(where: \.isEditing) { headsUpDisplay.showTranscribing(waitingForResult: true, editing: true) }
            else if active.contains(where: \.isPolishing) { headsUpDisplay.showTranscribing(waitingForResult: true, polishing: true) }
            else if active.isEmpty { headsUpDisplay.hide() }
            else { headsUpDisplay.showTranscribing(waitingForResult: active.contains { $0.streaming.beganDuringLoading }) }
        }
    }

    /// Ends the recording without touching earlier dictations that are still transcribing. The caller updates the
    /// phase once its delivery is registered, so the event tap never sees a moment with nothing recording or pending.
    private func endRecording() {
        stopWatchingForSilentMicrophone()
        modifierEditStarted = false
        recording = nil
        hotkeys.resetSession()
    }

    private func finishDelivery(_ delivery: UUID, outcome: DeliveryLifecycle.Outcome) {
        guard let pending = deliveries.removeValue(forKey: delivery), pending.lifecycle.finish(outcome) else { return }
        if let failure = FailureMessage.message(for: outcome, submissionIsUnsent: pending.submissionChord != nil) {
            reportFailure(failure)
        }
        if deliveries.isEmpty { latestDelivery = nil }
        updatePhase()
        // A newer recording keeps its listening display.
        if phase != .recording { updateHeadsUpDisplay() }
    }

    /// Escape cancels the recording if there is one, otherwise every dictation still transcribing.
    func cancel(playCue: Bool) {
        guard phase != .idle else { return }
        if let recording {
            dictationLog.notice("cancelled during recording")
            // Clearing the recording first guarantees that nothing it captured is transcribed or inserted.
            endRecording()
            updatePhase()
            recording.streaming.cancel()
            recorder.finish()
        } else {
            cancelDeliveries()
        }
        if playCue { cues.playStop(volume: settings.configuration.cueVolume) }
        lastMessage = nil
        updateHeadsUpDisplay()
    }

    private func cancelDeliveries() {
        guard !deliveries.isEmpty else { return }
        dictationLog.notice("cancelled during transcription")
        // Removing a delivery first guarantees that a transcription finishing later cannot insert anything.
        let cancelled = deliveries
        for (identifier, delivery) in cancelled {
            finishDelivery(identifier, outcome: .cancelled)
            delivery.task.cancel()
            delivery.streaming.cancel()
        }
        updatePhase()
    }



}
