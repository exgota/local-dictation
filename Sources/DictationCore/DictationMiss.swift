import Foundation

public enum DictationMiss: String, CaseIterable, Sendable, Codable {
    case focusMoved
    case noTextField
    case unconfirmed
    case clipboardChanged
    case secureField
    case modelUnavailable
    case microphoneDisconnected
    case deliveryTimedOut
    case transcriptionTimedOut

    public var completionMessage: String {
        switch self {
        case .focusMoved: return "Focus moved before the text was inserted."
        case .noTextField: return "No text field had focus."
        case .unconfirmed: return "Text insertion could not be confirmed."
        case .clipboardChanged: return "The clipboard changed before the text could be copied."
        case .secureField: return "Dictation was refused in a secure field."
        case .modelUnavailable: return "The speech model recovered; the text is available to paste."
        case .microphoneDisconnected: return "The microphone disconnected before recording finished."
        case .deliveryTimedOut: return "Text delivery timed out; check the target before using Paste Last Text."
        case .transcriptionTimedOut: return "Transcription timed out; no text was recovered."
        }
    }

    public func announcement(pasteShortcut: String?) -> String {
        switch self {
        case .focusMoved: return "Copied. Focus moved before it was typed. Press Command V to paste."
        case .noTextField: return "Copied. Nothing had a text cursor. Press Command V to paste."
        case .unconfirmed: return "Copied. The text may already be inserted. Check before pressing Command V to paste."
        case .clipboardChanged:
            let recovery = pasteShortcut.map { " Press \($0) to paste the last text." } ?? " Choose Paste Last Text from the menu."
            return "Your clipboard is newer, so the dictation was not copied." + recovery
        case .secureField: return "That is a password field. Nothing was typed, copied, or kept."
        case .modelUnavailable: return "The speech model recovered. Your dictation is copied. Press Command V to paste."
        case .microphoneDisconnected: return "The microphone disconnected. What it heard is copied. Press Command V to paste."
        case .deliveryTimedOut: return "Text delivery timed out. It may already be inserted. Check before using Paste Last Text."
        case .transcriptionTimedOut: return "Transcription timed out. No text was recovered."
        }
    }
}
