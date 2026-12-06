#if DEBUG || MOON_DIAGNOSTICS
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore
import TextProcessing

/// Runs correction learning end to end without a microphone, for `Tests/EndToEnd/run_correction_learning.py`.
///
/// Text arrives on standard input in place of the recognizer's output. Everything after that is the app's own code:
/// the transcript pipeline, the inserter, the observer, the event tap and the learned-corrections file. The settings
/// and the learned corrections live in the directory given on the command line, never in the app's own folder.
///
/// Each line of standard input is one command, and each command is answered with one line of JSON:
///
///     insert TEXT     prepare TEXT as a dictation, insert it into the focused field and follow it
///     dictate         a new dictation starts
///     state           what is being followed, the processor time used so far and the learned corrections
///     field           the frontmost application and its focused element
///     activate PID    bring an application to the front
///     forget          remove every learned correction
///     quit
@MainActor final class CorrectionLearningDiagnostics {
    private let settings: DictationSettings
    private let pipeline: TranscriptPipeline
    private let eventTap = HotkeyEventTap()
    private var keysSeen = 0
    private var conclusions: [[String: Any]] = []
    private lazy var observer = CorrectionObserver { [weak self] conclusion, source in
        guard let self else { return }
        let summary = self.pipeline.learnCorrections(
            from: conclusion.edit, keptPassage: conclusion.keptPassage, applicationName: source.applicationName,
            bundleIdentifier: source.bundleIdentifier)
        self.conclusions.append([
            "ending": conclusion.ending.rawValue, "hasEdit": conclusion.edit != nil, "hasKeptPassage": conclusion.keptPassage != nil,
            "activated": summary?.activated ?? 0, "proposed": summary?.proposed ?? 0, "retired": summary?.retired ?? 0,
            "declined": summary?.declined ?? 0,
        ])
    }

    static func run(directory: URL) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let diagnostics = CorrectionLearningDiagnostics(directory: directory)
        diagnostics.start()
        withExtendedLifetime(diagnostics) { application.run() }
        exit(0)
    }

    private init(directory: URL) {
        settings = DictationSettings(fileURL: directory.appendingPathComponent("settings.json"))
        settings.configuration.vocabularyCorrectionsEnabled = true
        settings.configuration.correctionLearning.isEnabled = true
        pipeline = TranscriptPipeline(settings: settings, vocabularyURL: directory.appendingPathComponent("vocabulary.json"))
    }

    private func start() {
        eventTap.onEvent = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.kind == .keyDown else { return }
                self.keysSeen += 1
                self.observer.keyDown(event)
            }
        }
        let isTapInstalled = eventTap.install()
        reply(["ready": true, "isTrustedForAccessibility": AXIsProcessTrusted(), "isEventTapInstalled": isTapInstalled,
               "bundleIdentifier": Bundle.main.bundleIdentifier ?? "", "processIdentifier": getpid()])
        let thread = Thread {
            while let line = readLine(strippingNewline: true) {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.handle(line) } }
            }
            DispatchQueue.main.async { exit(0) }
        }
        thread.name = "Correction learning commands"
        thread.start()
    }

    private func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "insert" where parts.count == 2:
            Task { await insert(parts[1]) }
        case "dictate":
            observer.dictationStarted()
            // The observer concludes on the next turn of the main run loop.
            DispatchQueue.main.async { MainActor.assumeIsolated { self.reply(self.state) } }
        case "state":
            reply(state)
        case "field":
            reply(field)
        case "activate" where parts.count == 2:
            guard let processIdentifier = pid_t(parts[1]) else { return reply(["error": "not a process identifier"]) }
            let application = AXUIElementCreateApplication(processIdentifier)
            let result = AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            reply(["activated": result == .success])
        case "forget":
            observer.cancel()
            conclusions.removeAll()
            settings.learnedCorrections.update { $0.remove(Set($0.corrections.map(\.id))) }
            reply(state)
        case "quit":
            observer.cancel()
            eventTap.uninstall()
            reply(["quit": true])
            exit(0)
        default:
            reply(["error": "unknown command"])
        }
    }

    /// The steps `DictationController` takes with a recognized text, in the same order.
    private func insert(_ text: String) async {
        guard let target = InsertionTarget.current() else { return reply(["outcome": "no application"]) }
        let prepared = pipeline.prepare(text, bundleIdentifier: target.bundleIdentifier)
        observer.concludeBeforeInsertion()
        let outcome = await TextInserter.insert(prepared.finalText, into: target)
        if case .inserted = outcome { observer.follow(prepared.finalText, in: target, configuration: settings.configuration) }
        var answer = state
        answer["outcome"] = String(describing: outcome)
        answer["text"] = prepared.finalText
        answer["application"] = target.bundleIdentifier ?? target.applicationName
        reply(answer)
    }

    private var state: [String: Any] {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        settings.learnedCorrections.refresh()
        return [
            "isObserving": observer.isObserving, "hasScheduledTimer": observer.hasScheduledTimer, "keysSeen": keysSeen,
            "processorSeconds": seconds(usage.ru_utime) + seconds(usage.ru_stime), "conclusions": conclusions,
            "corrections": settings.learnedCorrections.corrections.corrections.map { entry in
                ["mishearing": entry.mishearing, "canonical": entry.canonical, "isActive": entry.isActive,
                 "observations": entry.observations, "needsExtraConfirmation": entry.needsExtraConfirmation] as [String: Any]
            },
        ]
    }

    private var field: [String: Any] {
        guard let application = NSWorkspace.shared.frontmostApplication else { return ["application": ""] }
        var answer: [String: Any] = [
            "application": application.bundleIdentifier ?? "", "processIdentifier": application.processIdentifier,
            "isSecureInputEnabled": IsSecureEventInputEnabled(),
        ]
        guard let element = Accessibility.focusedElement(of: application.processIdentifier) else { return answer }
        for (name, attribute) in [("role", kAXRoleAttribute), ("subrole", kAXSubroleAttribute), ("description", kAXDescriptionAttribute),
                                  ("title", kAXTitleAttribute), ("value", kAXValueAttribute)] {
            if let value = Accessibility.string(element, attribute) { answer[name] = value }
        }
        if let window = Accessibility.element(element, kAXWindowAttribute), let title = Accessibility.string(window, kAXTitleAttribute) {
            answer["window"] = title
        }
        return answer
    }

    private func reply(_ answer: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        print(line)
    }
}
#endif
