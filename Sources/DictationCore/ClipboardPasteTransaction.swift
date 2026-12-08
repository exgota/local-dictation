import Foundation

public enum PasteOutcome: Equatable, Sendable {
    /// A process read the clipboard. The previous clipboard is restored, unless another process wrote
    /// to the clipboard in the meantime.
    case landed
    /// The transcript could not be written, so no paste shortcut was posted.
    case writeFailed
    /// A newer clipboard was found before the write. No paste shortcut was posted.
    case clipboardChanged
    /// No process read the clipboard within `readTimeout`. The transcript is left on the clipboard as plain text,
    /// unless another process wrote to the clipboard in the meantime.
    case notRead
}

/// The clipboard operations a paste needs. A test double implements them, so the transaction runs without the system
/// pasteboard.
@MainActor public protocol PasteboardAccessing: AnyObject {
    associatedtype Snapshot
    var changeCount: Int { get }
    /// True when the contents arrived from another device. Answering fetches no data from that device.
    var holdsContentsFromAnotherDevice: Bool { get }
    /// Copies every item and type currently on the clipboard. Contents from another device are not copied, so their
    /// snapshot is empty.
    func takeSnapshot() -> Snapshot
    func restore(_ snapshot: Snapshot)
    /// Puts `text` on the clipboard as data supplied on demand. `onRead` runs when a process first reads it.
    func writeOnDemand(_ text: String, onRead: @escaping @MainActor () -> Void) -> (succeeded: Bool, changeCount: Int)
    func writePlainText(_ text: String)
}

/// Pastes a transcript through the clipboard: takes a snapshot of the clipboard, writes the transcript, posts
/// Command-V, and restores the snapshot after a read, subject to the conditions below.
///
/// The transcript is offered as on-demand clipboard data. The first process to read it calls back into this process,
/// and that callback is the first sign of a paste. Later reads are served from the clipboard's copy without a callback,
/// so the callback cannot tell the target's read from a clipboard manager's read that came first. The previous
/// clipboard is therefore restored only once the target shows the text, or `restoreDelay` after the first read when it
/// does not, and only if no other process wrote to the clipboard in the meantime. If nothing reads the transcript
/// within `readTimeout`, the transcript is left on the clipboard as plain text for the user to paste, again only if no
/// other process wrote to the clipboard.
///
/// Contents that arrived from another device are not a copy made on this Mac. They do not stop a paste, and they are
/// never read: reading them fetches each type over the network on the main thread. The other device still holds them,
/// and the clipboard here is left empty after the paste.
@MainActor public final class ClipboardPasteTransaction<Pasteboard: PasteboardAccessing> {
    public struct Timing: Sendable {
        /// Seconds to wait for the first read after Command-V.
        public var readTimeout: TimeInterval
        /// Seconds after the first read before the previous clipboard is restored, when the target does not show the
        /// text sooner. Long enough for a target that reads after a clipboard manager.
        public var restoreDelay: TimeInterval
        /// Seconds between checks for a read and for the text in the target.
        public var pollInterval: TimeInterval

        public init(readTimeout: TimeInterval = 1.5, restoreDelay: TimeInterval = 1.0, pollInterval: TimeInterval = 0.02) {
            self.readTimeout = readTimeout
            self.restoreDelay = restoreDelay
            self.pollInterval = pollInterval
        }
    }

    private let pasteboard: Pasteboard
    private let timing: Timing
    private let clock: () -> TimeInterval

    public init(pasteboard: Pasteboard, timing: Timing = Timing(), clock: @escaping () -> TimeInterval) {
        self.pasteboard = pasteboard
        self.timing = timing
        self.clock = clock
    }

    /// Runs the transaction. It calls `postPasteShortcut`, which posts Command-V, once the transcript is on the
    /// clipboard. `onLanded` runs once, at the first read, before the restore. `showsText` reports whether the target
    /// now shows the transcript; it returns false where the target cannot be read, and the restore then waits the full
    /// `restoreDelay`.
    public func paste(
        _ text: String, expectedChangeCount: Int? = nil, postPasteShortcut: () -> Void,
        onLanded: () -> Void = {}, showsText: () -> Bool = { false }
    ) async -> PasteOutcome {
        guard mayReplace(since: expectedChangeCount ?? pasteboard.changeCount) else { return .clipboardChanged }
        let snapshotChangeCount = pasteboard.changeCount
        var snapshot = pasteboard.takeSnapshot()
        // Snapshotting promised data can block while another application copies. Never overwrite that copy.
        guard mayReplace(since: snapshotChangeCount) else { return .clipboardChanged }
        // Contents from another device that arrived meanwhile replaced what the snapshot holds, so retake it.
        if pasteboard.changeCount != snapshotChangeCount { snapshot = pasteboard.takeSnapshot() }
        var firstRead: TimeInterval?
        let write = pasteboard.writeOnDemand(text) { [clock] in
            if firstRead == nil { firstRead = clock() }
        }
        let ownChangeCount = write.changeCount
        guard write.succeeded else {
            if pasteboard.changeCount == ownChangeCount { pasteboard.restore(snapshot) }
            return .writeFailed
        }
        let start = clock()
        postPasteShortcut()

        while firstRead == nil && clock() - start < timing.readTimeout {
            await sleep(timing.pollInterval)
        }
        let outcome: PasteOutcome
        if let firstRead {
            onLanded()
            while clock() - firstRead < timing.restoreDelay && !showsText() {
                await sleep(timing.pollInterval)
            }
            outcome = .landed
        } else {
            outcome = .notRead
        }
        switch outcome {
        case .landed: if pasteboard.changeCount == ownChangeCount { pasteboard.restore(snapshot) }
        case .notRead: if mayReplace(since: ownChangeCount) { pasteboard.writePlainText(text) }
        case .writeFailed, .clipboardChanged: break
        }
        return outcome
    }

    /// Whether the clipboard may be written: nothing was written since `changeCount`, or what was written arrived from
    /// another device.
    private func mayReplace(since changeCount: Int) -> Bool {
        pasteboard.changeCount == changeCount || pasteboard.holdsContentsFromAnotherDevice
    }

    private func sleep(_ seconds: TimeInterval) async {
        await Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }.value
    }
}
