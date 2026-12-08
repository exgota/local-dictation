/// What `DictationController.lastMessage` says when something the user asked for did not happen.
enum FailureMessage {
    static let submissionHeldBack = "Inserted, but not sent. Press ⌘Return to send."
    static let submissionMissed = "⌘Return was not sent. Press it again to send."
    static let editDuringDictation = "Finish dictating before you edit a selection."
    static let modelUnavailable = "Speech model unavailable. The recording is waiting for it."

    static func editNotApplied(_ cause: String, pasteShortcut: String?) -> String {
        let recovery = pasteShortcut.map { "Press \($0) to paste the edit." } ?? "Paste Last Text has the edit."
        return "\(cause), so nothing was replaced. \(recovery)"
    }

    /// Nil when there is nothing to report: the text arrived, the user cancelled, or the parked moon shows the miss.
    /// `submissionIsUnsent` is true when a Command-Return was kept back for this dictation and never sent.
    static func message(for outcome: DeliveryLifecycle.Outcome, submissionIsUnsent: Bool) -> String? {
        switch outcome {
        case .inserted: submissionIsUnsent ? submissionHeldBack : nil
        case .refused(let reason): submissionIsUnsent ? "\(reason) Nothing was sent." : reason
        case .parked, .cancelled: nil
        }
    }
}
