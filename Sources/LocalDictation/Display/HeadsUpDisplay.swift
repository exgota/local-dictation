import AppKit
import DictationCore
import QuartzCore

/// The recording indicator: a nonactivating panel near the bottom of the screen with the grey capsule. Bars while a
/// voice is heard or worked on, an icon alone in a 50 pt circle when something happened and there is nothing to do,
/// and an icon with the action when there is. `RecordingIndicatorModel` holds the states and motion; this class maps
/// the dictation's events onto them, runs the level pipeline and draws only frames that change.
@MainActor final class HeadsUpDisplayController {
    /// What a stopped dictation is waiting on.
    enum Work { case waitingForModel, polishing, editing }

    private static let bottomMargin: CGFloat = 32
    private typealias State = RecordingIndicatorModel.State
    private struct PendingPark {
        let reason: DictationMiss
        let announcement: String
        let label: RecordingIndicatorModel.Label?
        let clipboardChangeCount: Int?
    }

    private let observesPasteEvents: Bool
    private let displaysPanel: Bool
    private let panel: NSPanel
    private let view = RecordingIndicatorView(frame: NSRect(origin: .zero, size: RecordingIndicatorDrawing.canvasSize))
    private(set) var model = RecordingIndicatorModel()
    private var analyzer = IndicatorLevelAnalyzer()
    private var pendingSquares = 0.0
    private var pendingSamples = 0
    private var displayLink: CADisplayLink?
    private lazy var displayLinkTarget = DisplayLinkTarget { [weak self] link in self?.tick(link) }
    private var lastTimestamp: CFTimeInterval?
    private var drawnKey: [Double]?
    private var screen: NSScreen?
    private var listensForInstruction = false
    private var pendingPark: PendingPark?
    private var parkedChangeCount: Int?
    private var wasParked = false
    private lazy var pasteMonitor = ParkPasteMonitor { [weak self] event in
        self?.observePaste(event, clipboardChangeCount: NSPasteboard.general.changeCount)
    }

    var onParkVisibilityChanged: () -> Void = {}
    /// Diagnostics only: a fixed Reduce Motion setting, a backing scale, and a level given by seconds of listening.
    var reduceMotionOverride: Bool?
    var scaleOverride: Double?
    var levelOverride: ((Double) -> (level: Double, isOpen: Bool))?
    private var listeningClock = 0.0

    /// `displaysPanel` false keeps everything off screen and stops the display timer; tests then drive `advance(by:)`.
    init(observesPasteEvents: Bool = true, displaysPanel: Bool = true) {
        self.observesPasteEvents = observesPasteEvents
        self.displaysPanel = displaysPanel
        panel = HeadsUpDisplayPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = view
    }

    var isVisible: Bool { panel.isVisible }
    /// A miss is on screen, or the paste that released one.
    var isParked: Bool { model.state.isMiss }
    var state: RecordingIndicatorModel.State { model.state }

    // MARK: Dictation events

    func showListening(on screen: NSScreen, instruction: Bool = false) {
        listensForInstruction = instruction
        let target: State = instruction ? .instruction : .listening
        pendingPark = nil
        if model.state.isLive {
            if model.state != .appearing && model.state != target { enter(target) }
            return
        }
        analyzer = IndicatorLevelAnalyzer()
        listeningClock = 0
        pendingSquares = 0
        pendingSamples = 0
        if model.state == .microphoneSilent { enter(target) } else { enter(.appearing, next: target) }
        present(on: screen)
    }

    func resumeListening() { showListening(on: screen ?? NSScreen.screenWithMouse(), instruction: listensForInstruction) }

    func showSilentMicrophone() {
        guard model.state != .microphoneSilent else { return }
        enter(.microphoneSilent)
        present(on: panel.isVisible ? (screen ?? NSScreen.screenWithMouse()) : NSScreen.screenWithMouse())
    }

    /// The recording stopped and nothing is left to show: the bars settle to rest and the capsule leaves.
    func showStopped() {
        if model.state.isLive { enter(.stopped) }
        else if model.state == .microphoneSilent { enter(.hidden) }
    }

    /// The recording, or the work on it, was discarded: the bars drop below rest and sink as the capsule leaves.
    func showCancelled() {
        if model.state.isLive || model.state.isWorking { enter(.cancelled) }
        else if model.state == .microphoneSilent { enter(.hidden) }
    }

    /// The bars dim and ripple from where they froze until the text is typed. A miss on screen keeps its place.
    func showWorking(_ work: Work) {
        guard !isParked else { return }
        let target: State = switch work {
        case .waitingForModel: .waiting
        case .polishing: .polishing
        case .editing: .editing
        }
        guard model.state != target else { return }
        enter(target)
        if target != .waiting, NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [
                .announcement: target.accessibilityLabel, .priority: NSAccessibilityPriorityLevel.low.rawValue,
            ])
        }
        present(on: screen ?? NSScreen.screenWithMouse())
    }

    /// Text delivery can request dismissal. Stopping and cancelling always finish their own 0.24 s, and a miss stays
    /// for its own time.
    func hide() {
        guard !isParked, model.state != .stopped, model.state != .cancelled, model.state != .hidden else { return }
        enter(.hidden)
    }

    /// One capture buffer. The level pipeline averages everything that arrived since its last step.
    func receive(_ level: MicrophoneLevel) {
        pendingSquares += level.voiceSumOfSquares
        pendingSamples += level.sampleCount
    }

    // MARK: Misses

    func showPark(reason: DictationMiss, clipboardChangeCount: Int?, pasteShortcut: String?) {
        let announcement = reason.announcement(pasteShortcut: pasteShortcut)
        NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [
            .announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        let pending = PendingPark(reason: reason, announcement: announcement,
                                  label: Self.label(for: reason, pasteShortcut: pasteShortcut), clipboardChangeCount: clipboardChangeCount)
        // A newer recording keeps the screen until it stops.
        if Self.holdsPark(model.state) {
            pendingPark = pending
            return
        }
        presentPark(pending)
    }

    /// The words a miss shows: only what to do, in the fewest words. Nothing to do is the icon alone.
    static func label(for reason: DictationMiss, pasteShortcut: String?) -> RecordingIndicatorModel.Label? {
        switch reason {
        case .focusMoved, .noTextField, .unconfirmed, .modelUnavailable, .microphoneDisconnected:
            return .init(parts: [RecordingIndicatorDrawing.labelPart(.key, "⌘V")])
        case .clipboardChanged:
            // A cleared shortcut shows the command's name in words in place of the keycap.
            return .init(parts: [pasteShortcut.map { RecordingIndicatorDrawing.labelPart(.key, $0) }
                ?? RecordingIndicatorDrawing.labelPart(.text, "Paste Last Text")])
        case .secureField: return nil
        case .deliveryTimedOut: return .init(parts: [RecordingIndicatorDrawing.labelPart(.text, "Check what got typed")])
        case .transcriptionTimedOut: return .init(parts: [RecordingIndicatorDrawing.labelPart(.text, "Say it again")])
        }
    }

    static func state(for reason: DictationMiss) -> RecordingIndicatorModel.State {
        switch reason {
        case .focusMoved, .noTextField, .unconfirmed, .modelUnavailable, .microphoneDisconnected: .copied
        case .clipboardChanged: .clipboardNewer
        case .secureField: .passwordRefused
        case .deliveryTimedOut: .deliveryTimedOut
        case .transcriptionTimedOut: .transcriptionTimedOut
        }
    }

    private static func holdsPark(_ state: State) -> Bool { state.isLive || state == .microphoneSilent || state == .cancelled }

    private func presentPark(_ pending: PendingPark) {
        pendingPark = nil
        parkedChangeCount = pending.clipboardChangeCount
        enter(Self.state(for: pending.reason), label: pending.label, accessibilityLabel: pending.announcement)
        present(on: panel.isVisible ? (screen ?? NSScreen.screenWithMouse()) : NSScreen.screenWithMouse())
    }

    /// Observe app-delivered events, including synthetic pastes that bypass the HID hotkey tap.
    func observePaste(_ event: NSEvent, clipboardChangeCount: Int) {
        guard ParkPasteMonitor.isCommandPaste(event) else { return }
        observePaste(clipboardChangeCount: clipboardChangeCount)
    }

    /// Only a paste of the displayed dictation shows Pasted.
    func observePaste(clipboardChangeCount: Int) {
        guard isParked, model.state != .pasted, parkedChangeCount == clipboardChangeCount else { return }
        releasePark()
    }

    /// The paste of the parked text landed: the key fades and the icon turns into the check.
    func releasePark() {
        guard isParked, model.state != .pasted, model.state != .passwordRefused else { return }
        enter(.pasted)
    }

    func dismissPark() {
        pendingPark = nil
        guard isParked else { return }
        enter(.hidden)
    }

    // MARK: Presentation

    private func enter(_ state: State, next: State? = nil, label: RecordingIndicatorModel.Label? = nil,
                       accessibilityLabel: String? = nil) {
        model.reduceMotion = reducesMotion
        model.setState(state, next: next, label: label)
        stateChanged(accessibilityLabel: accessibilityLabel)
    }

    private func stateChanged(accessibilityLabel: String? = nil) {
        if let accessibilityLabel { view.setAccessibilityLabel(accessibilityLabel) }
        else if !model.state.isMiss || model.state == .pasted { view.setAccessibilityLabel(model.state.accessibilityLabel) }
        if isParked != wasParked {
            wasParked = isParked
            if isParked, observesPasteEvents { pasteMonitor.start() }
            onParkVisibilityChanged()
        }
        if !isParked || model.state == .pasted { pasteMonitor.stop() }
        if !isParked { parkedChangeCount = nil }
    }

    private func present(on screen: NSScreen) {
        guard displaysPanel else { return }
        if !panel.isVisible {
            self.screen = screen
            let frame = screen.visibleFrame
            let pillBottom = RecordingIndicatorDrawing.canvasSize.height - RecordingIndicatorDrawing.capsuleCenter.y
                - RecordingIndicatorModel.Layout.pillHeight / 2
            panel.setFrameOrigin(NSPoint(x: (frame.midX - RecordingIndicatorDrawing.canvasSize.width / 2).rounded(),
                                         y: frame.minY + Self.bottomMargin - pillBottom))
            drawnKey = nil
            draw()
            panel.orderFrontRegardless()
        }
        startDisplayLink()
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = view.displayLink(target: displayLinkTarget, selector: #selector(DisplayLinkTarget.fire(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTimestamp = CACurrentMediaTime()
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = nil
    }

    private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0.001, now - (lastTimestamp ?? now)))
        lastTimestamp = now
        advance(by: dt)
    }

    /// One display frame: the level pipeline, the model, and a draw only if the picture changed.
    func advance(by dt: Double) {
        if model.state.isLive {
            analyzer.process(meanSquare: pendingSamples > 0 ? pendingSquares / Double(pendingSamples) : nil, dt: dt)
            listeningClock += dt
            let level = levelOverride?(listeningClock) ?? (level: analyzer.level, isOpen: analyzer.isOpen)
            model.level = level.level
            model.gateIsOpen = level.isOpen
        }
        pendingSquares = 0
        pendingSamples = 0
        model.reduceMotion = reducesMotion
        model.hovered = displaysPanel && panel.isVisible && pointerIsOverCapsule()
        let previous = model.state
        model.update(by: dt)
        if model.state != previous { stateChanged() }
        if let pendingPark, !Self.holdsPark(model.state) { presentPark(pendingPark) }
        draw()
    }

    private func draw() {
        guard displaysPanel else { return }
        guard let frame = model.frame() else {
            view.layer?.contents = nil
            drawnKey = nil
            stopDisplayLink()
            panel.orderOut(nil)
            return
        }
        let scale = scaleOverride ?? Double(max(1, panel.backingScaleFactor))
        let key = frame.drawKey(scale: scale) + [scale]
        guard key != drawnKey, let image = RecordingIndicatorDrawing.image(frame, scale: scale) else { return }
        drawnKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.contentsScale = scale
        view.layer?.contents = image
        CATransaction.commit()
    }

    private var reducesMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func pointerIsOverCapsule() -> Bool {
        let point = view.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        let center = RecordingIndicatorDrawing.capsuleCenter
        return abs(point.x - center.x) <= max(RecordingIndicatorModel.Layout.circle, model.width) / 2
            && abs((view.bounds.height - point.y) - center.y) <= RecordingIndicatorModel.Layout.pillHeight / 2
    }
}

/// The indicator's drawing surface: layer contents set once per changed frame. VoiceOver reads it as an image.
private final class RecordingIndicatorView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .nearest
        layer?.minificationFilter = .nearest
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
}

/// The display link's target. The link is added to the main run loop, so it fires on the main actor.
@MainActor private final class DisplayLinkTarget: NSObject {
    private let action: (CADisplayLink) -> Void
    init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
    @objc func fire(_ link: CADisplayLink) { action(link) }
}

private final class HeadsUpDisplayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
