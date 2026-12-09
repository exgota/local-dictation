import Foundation

/// What a synthetic Command-C left on the clipboard, judged before Edit Mode treats it as the selected text.
///
/// Visual Studio Code, Cursor and other editors built on it copy the whole current line when nothing is selected
/// (`editor.emptySelectionClipboard`, on by default). They mark that copy in the `vscode-editor-data` clipboard type
/// with `"isFromEmptySelection": true`, which is the only way to tell it from a real selection.
public enum SelectionCopyInspection {
    public enum Outcome: Equatable, Sendable {
        /// The copy holds the selected text.
        case selection(String)
        /// The editor copied the current line because nothing was selected.
        case emptySelectionCopy
        /// Nothing wrote to the clipboard, so nothing was selected or the application ignored Command-C.
        case clipboardUnchanged
        /// The clipboard changed but holds no text, or only whitespace.
        case noText
    }

    public static let editorDataType = "vscode-editor-data"

    public static func inspect(changeCountBefore: Int, changeCountAfter: Int, string: String?, editorData: Data?) -> Outcome {
        guard changeCountAfter != changeCountBefore else { return .clipboardUnchanged }
        if let editorData, let object = try? JSONSerialization.jsonObject(with: editorData) as? [String: Any],
           object["isFromEmptySelection"] as? Bool == true {
            return .emptySelectionCopy
        }
        guard let string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .noText }
        return .selection(string)
    }
}

/// The selection as Accessibility reported it. Nil parts were not exposed.
public struct SelectedTextSnapshot: Equatable, Sendable {
    public var location: Int?
    public var length: Int?
    public var text: String?

    public init(location: Int? = nil, length: Int? = nil, text: String? = nil) {
        self.location = location
        self.length = length
        self.text = text
    }

    /// Accessibility reports a selection: a range of nonzero length, or nonblank selected text.
    public var hasSelection: Bool {
        if let length, length > 0 { return true }
        return text.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    }
}

/// Decides, just before the edited text is pasted, whether the field and selection are still the ones captured when
/// Edit Mode started. A paste replaces whatever is selected at that moment, so any doubt aborts the replacement.
public enum SelectionReplacementCheck {
    public enum Verdict: Equatable, Sendable {
        case proceed
        /// Another application, window or field has focus.
        case focusMoved
        /// The same field has focus, but the selection moved or its text changed.
        case selectionChanged
    }

    /// `isSameField` is true when the captured application is frontmost and its focused element is the captured one.
    public static func verdict(isSameField: Bool, captured: SelectedTextSnapshot, current: SelectedTextSnapshot?)
        -> Verdict
    {
        guard isSameField else { return .focusMoved }
        if let location = captured.location, let length = captured.length {
            guard let current, current.location == location, current.length == length else { return .selectionChanged }
        }
        if let text = captured.text, let currentText = current?.text, currentText != text { return .selectionChanged }
        // A selection read only from the clipboard copy is checked by focus alone. It must still be a selection.
        if let current, current.location != nil || current.text != nil, !current.hasSelection { return .selectionChanged }
        return .proceed
    }
}

/// Recognizes applications built on Chromium or Electron, whose Accessibility trees often omit the selected text. Only
/// these get the Command-C fallback, so editors with their own text engines are never sent a blind copy.
public enum ChromiumApplicationDetector {
    static let bundleIdentifiers: Set<String> = [
        "com.google.chrome", "com.google.chrome.canary", "com.brave.browser", "com.microsoft.edgemac",
        "company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera", "org.chromium.chromium",
    ]

    /// `frameworkNames` lists the bundles in the application's `Contents/Frameworks` folder.
    public static func isChromiumBased(bundleIdentifier: String?, frameworkNames: [String]) -> Bool {
        if let bundleIdentifier, bundleIdentifiers.contains(bundleIdentifier.lowercased()) { return true }
        return frameworkNames.contains { name in
            name == "Electron Framework.framework" || name == "Chromium Embedded Framework.framework"
                || (name.hasSuffix(" Framework.framework") && name.contains("Chrom"))
        }
    }
}
