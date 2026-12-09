#if MOON_DIAGNOSTICS
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import DictationCore

struct LiveGUIFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor func requireGUIObservation(_ condition: Bool, _ message: String) throws {
    if !condition { throw LiveGUIFailure(message) }
}

@MainActor func waitForGUIObservation(_ message: String, timeout: Double = 3, until condition: () -> Bool) async throws {
    let deadline = monotonicSeconds() + timeout
    while !condition() {
        if monotonicSeconds() >= deadline { throw LiveGUIFailure(message) }
        try await Task.sleep(for: .milliseconds(30))
    }
}

/// Every target belongs to a newly launched process. Only a window with the fixture marker
/// can receive test input. Terminal is used for read-only policy checks and receives no keys.
@MainActor struct LiveGUIFixture {
    enum Kind: String { case textEdit = "TextEdit", chrome = "Chrome", electron = "Electron", terminal = "Terminal" }

    let kind: Kind
    let application: NSRunningApplication
    let document: URL?
    let marker: String
    let webPage: URL?
    var pid: pid_t { application.processIdentifier }
    var isWeb: Bool { kind == .chrome || kind == .electron }

    static func launch(_ kind: Kind, in directory: URL, context: Bool = false, coldAccessibility: Bool = false) async throws -> Self {
        let marker = "Fixture-" + UUID().uuidString
        let root = directory.appendingPathComponent(marker, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.activates = true
        configuration.environment = ["CFFIXED_USER_HOME": root.path, "HOME": root.path]
        configuration.arguments = ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        var documents: [URL] = []
        var executable: URL?
        var webPage: URL?
        switch kind {
        case .terminal:
            executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        case .textEdit:
            executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
            let document = root.appendingPathComponent(marker + ".txt")
            try (context ? "ZorblaxianKestrel QuasitronPipeline" : "").write(to: document, atomically: true, encoding: .utf8)
            documents = [document]
        case .chrome, .electron:
            let page = root.appendingPathComponent("verification.html")
            webPage = page
            try html(marker: marker, context: context).write(to: page, atomically: true, encoding: .utf8)
            configuration.arguments = ["--user-data-dir=" + root.appendingPathComponent("profile").path, "--no-first-run",
                "--no-default-browser-check", "--disable-search-engine-choice-screen", "--disable-background-networking",
                "--disable-sync", "--password-store=basic", "--use-mock-keychain"]
            if !coldAccessibility { configuration.arguments.append("--force-renderer-accessibility") }
            if kind == .chrome {
                executable = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
                configuration.arguments.append("--app=" + page.absoluteString)
            } else {
                executable = LiveGUIVerification.electronBundle
                let main = root.appendingPathComponent("main.js")
                try """
                const {app, BrowserWindow} = require('electron')
                let window
                app.whenReady().then(() => {
                  window = new BrowserWindow({width: 740, height: 540})
                  window.loadFile(require('path').join(__dirname, 'verification.html'))
                })
                app.on('window-all-closed', () => app.quit())
                """.write(to: main, atomically: true, encoding: .utf8)
                configuration.arguments.append(main.path)
            }
        }
        guard let executable, let identifier = Bundle(url: executable)?.bundleIdentifier else {
            throw LiveGUIFailure("Cannot locate \(kind.rawValue).")
        }
        let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).map(\.processIdentifier))
        let application: NSRunningApplication
        if documents.isEmpty {
            application = try await NSWorkspace.shared.openApplication(at: executable, configuration: configuration)
        } else {
            application = try await NSWorkspace.shared.open(documents, withApplicationAt: executable, configuration: configuration)
        }
        guard application.bundleIdentifier == identifier, !existing.contains(application.processIdentifier),
              application.bundleURL?.resolvingSymlinksInPath() == executable.resolvingSymlinksInPath() else {
            throw LiveGUIFailure("Launch did not return a fresh \(kind.rawValue) process.")
        }
        let fixture = Self(kind: kind, application: application, document: documents.first, marker: marker, webPage: webPage)
        do {
            try await fixture.activate()
            if coldAccessibility {
                try await waitForGUIObservation("Electron did not acknowledge DOM field focus.", timeout: 10) {
                    (try? fixture.window()).flatMap { Accessibility.string($0, kAXTitleAttribute) }?.hasSuffix("|field-ready|") == true
                }
            }
            if fixture.isWeb && !coldAccessibility {
                Accessibility.enableTree(of: AXUIElementCreateApplication(fixture.pid), processIdentifier: fixture.pid)
                try await waitForGUIObservation("The scratch web field did not receive focus.", timeout: 10) {
                    (try? fixture.field()).flatMap { Accessibility.string($0, kAXRoleAttribute) } == kAXTextAreaRole
                }
            }
            return fixture
        } catch {
            _ = application.forceTerminate()
            throw error
        }
    }

    func activate() async throws {
        _ = application.activate(options: [])
        try await waitForGUIObservation("The \(kind.rawValue) fixture window did not become frontmost.", timeout: 15) {
            (try? window()) != nil
        }
    }

    func window() throws -> AXUIElement {
        guard !application.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let window = Accessibility.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else {
            throw LiveGUIFailure("Focus left the scratch \(kind.rawValue) process.")
        }
        if let document {
            let actual = Accessibility.string(window, kAXDocumentAttribute).flatMap(URL.init(string:))
            guard actual?.resolvingSymlinksInPath() == document.resolvingSymlinksInPath() else {
                throw LiveGUIFailure("The front TextEdit document is outside the fixture.")
            }
        } else if isWeb {
            guard Accessibility.string(window, kAXTitleAttribute)?.hasPrefix(marker + "|") == true else {
                throw LiveGUIFailure("The front browser window is outside the fixture.")
            }
        }
        return window
    }

    func field() throws -> AXUIElement {
        let window = try window()
        guard let field = Accessibility.focusedElement(of: pid),
              let fieldWindow = Accessibility.element(field, kAXWindowAttribute), CFEqual(fieldWindow, window) else {
            throw LiveGUIFailure("The focused field does not belong to the scratch window.")
        }
        return field
    }

    func target() throws -> InsertionTarget {
        let field = try field()
        guard let target = InsertionTarget.current(), target.processIdentifier == pid, let actual = target.focusedElement,
              CFEqual(field, actual), !target.wasSecure else { throw LiveGUIFailure("Cannot capture the scratch field.") }
        return target
    }

    func value() throws -> String {
        guard let value = Accessibility.string(try field(), kAXValueAttribute) else { throw LiveGUIFailure("Unreadable fixture field.") }
        return value
    }

    private func select(_ range: NSRange) throws {
        let field = try field()
        var requested = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &requested),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success,
              let actual = Accessibility.selectedRange(field), actual.location == range.location, actual.length == range.length
        else { throw LiveGUIFailure("Cannot position the fixture selection.") }
    }

    func setText(_ text: String, selection: NSRange? = nil) async throws {
        let range = selection ?? NSRange(location: text.utf16.count, length: 0)
        if let webPage {
            // Reload only the verified scratch page. The new DOM acknowledges the actual selection
            // in its window title, even on Chromium versions where AX cannot write the range.
            let generation = UUID().uuidString
            let seed = WebSelection(text: text, start: range.location, end: NSMaxRange(range), generation: generation)
            let encoded = try JSONEncoder().encode(seed).base64EncodedString()
            try Self.html(marker: marker, context: false, encodedSelection: encoded).write(to: webPage, atomically: true, encoding: .utf8)
            try command(kVK_ANSI_R)
            let receipt = "|\(generation)|\(range.location)|\(NSMaxRange(range))|"
            try await waitForGUIObservation("The scratch page did not confirm its DOM value and selection.") {
                guard let window = try? self.window(), let title = Accessibility.string(window, kAXTitleAttribute),
                      title.contains(receipt), let field = try? self.field(),
                      Accessibility.string(field, kAXRoleAttribute) == kAXTextAreaRole else { return false }
                return Accessibility.string(field, kAXValueAttribute) == text
            }
            return
        }
        let field = try field()
        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString) == .success else {
            throw LiveGUIFailure("Cannot seed the scratch document.")
        }
        try await waitForGUIObservation("Scratch document did not accept the starting text.") { (try? value()) == text }
        try select(range)
    }

    /// Only the stop chord goes through HID. Other fixture setup and undo shortcuts are PID-targeted.
    func command(_ code: Int, throughHotkey: Bool = false) throws {
        guard kind != .terminal, !throughHotkey || code == kVK_Return else { throw LiveGUIFailure("Unsafe key destination.") }
        _ = try field()
        guard let source = CGEventSource(stateID: .privateState) else { throw LiveGUIFailure("No keyboard source.") }
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: UInt16(code), keyDown: down) else {
                throw LiveGUIFailure("Cannot create test key.")
            }
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: 0)
            if throughHotkey { event.post(tap: .cghidEventTap) } else { event.postToPid(pid) }
        }
    }

    struct Submission: Codable { let time: Double; let value: String; let pasteTime: Double? }
    func submissions() throws -> [Submission] {
        guard let title = Accessibility.string(try window(), kAXTitleAttribute),
              let encoded = title.components(separatedBy: "|").dropFirst().first,
              let data = Data(base64Encoded: encoded) else { throw LiveGUIFailure("Missing web submission log.") }
        return try JSONDecoder().decode([Submission].self, from: data)
    }

    private struct WebSelection: Encodable {
        let text: String
        let start: Int
        let end: Int
        let generation: String
    }

    private static func html(marker: String, context: Bool, encodedSelection: String = "") -> String {
        """
        <!doctype html><meta charset="utf-8"><title>\(marker)|W10=|</title>
        \(context ? "<p>ZorblaxianKestrel QuasitronPipeline</p><p>Try Wispr today.</p>" : "")
        <form><textarea autofocus aria-label="Verification input"></textarea></form>
        <script>
        const field = document.querySelector('textarea'), form = field.form, submissions = [];
        if (\(context ? "true" : "false")) {
          window.addEventListener('pageshow', () => requestAnimationFrame(() => {
            field.focus();
            if (document.activeElement === field && field.value === '') document.title += '|field-ready|';
          }));
        }
        let pasteTime = null;
        const encodedSelection = '\(encodedSelection)';
        if (encodedSelection) {
          window.addEventListener('pageshow', () => {
            const bytes = Uint8Array.from(atob(encodedSelection), character => character.charCodeAt(0));
            const seed = JSON.parse(new TextDecoder().decode(bytes));
            field.value = seed.text;
            field.focus();
            field.setSelectionRange(seed.start, seed.end);
            document.title = '\(marker)|W10=|' + [seed.generation, field.selectionStart, field.selectionEnd, ''].join('|');
          });
        }
        field.addEventListener('input', event => {
          if (event.inputType === 'insertFromPaste') pasteTime = performance.now();
        });
        field.addEventListener('keydown', event => {
          if (event.metaKey && event.key === 'Enter') {
            event.preventDefault();
            form.requestSubmit();
          }
        });
        form.addEventListener('submit', event => {
          event.preventDefault();
          submissions.push({time: performance.now(), value: field.value, pasteTime});
          document.title = '\(marker)|' + btoa(JSON.stringify(submissions)) + '|';
        });
        </script>
        """
    }
}
#endif
