import Foundation

/// A Command-Return pressed while a dictation is still on its way is kept back and sent after that dictation's text.
enum SubmissionHold {
    struct PendingDictation: Equatable {
        let identifier: UUID
        let stoppedAt: TimeInterval
        /// The application the text goes to, or nil when nothing can be sent after it: an edit, an interrupted
        /// recording, a password field or an application that takes no dictation.
        let processIdentifier: pid_t?
        /// Waiting for a speech model that is unavailable.
        var isRetained = false
        /// The model was unavailable, so the text will be copied rather than inserted.
        var requiresRecovery = false
    }

    /// The dictation a Command-Return belongs to: the most recent one, if its text can still be inserted.
    static func recipient(among pending: [PendingDictation]) -> PendingDictation? {
        // Dictations are inserted in order, so one waiting for the model holds up every later one.
        guard !pending.contains(where: \.isRetained),
              let latest = pending.max(by: { $0.stoppedAt < $1.stoppedAt }),
              latest.processIdentifier != nil, !latest.requiresRecovery else { return nil }
        return latest
    }

    /// Whether the event tap keeps Command-Return from the application in front. Pressed in any other application,
    /// it is the user's own send and passes through.
    static func holdsCommandReturn(among pending: [PendingDictation], frontmostProcessIdentifier: pid_t?) -> Bool {
        guard let frontmostProcessIdentifier else { return false }
        return recipient(among: pending)?.processIdentifier == frontmostProcessIdentifier
    }
}
