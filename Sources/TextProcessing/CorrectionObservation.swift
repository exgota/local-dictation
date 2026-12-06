import Foundation

/// What Accessibility reports about the dictated field at one moment.
public struct FieldReading: Equatable, Sendable {
    /// The field still has keyboard focus in the frontmost application.
    public var isFocused: Bool
    /// The whole text of the field, or nil when it could not be read.
    public var value: String?
    /// The end of the selection in UTF-16 units, or nil when unknown. It is a hint only: web views report offsets that
    /// do not always match their text.
    public var insertionPoint: Int?

    public init(isFocused: Bool = true, value: String?, insertionPoint: Int? = nil) {
        self.isFocused = isFocused
        self.value = value
        self.insertionPoint = insertionPoint
    }
}

/// The dictated passage as it was inserted and as the user left it, each with a few unchanged words of the field on
/// both sides.
public struct ObservedEdit: Equatable, Sendable {
    public let before: String
    public let after: String
    /// The passage starts at the beginning of the field.
    public let beginsField: Bool

    public init(before: String, after: String, beginsField: Bool) {
        self.before = before
        self.after = after
        self.beginsField = beginsField
    }
}

/// Follows one dictated passage after its insertion and decides whether the text the user left in its place can be
/// trusted as a finished correction. It holds no reference to the field: the caller feeds it readings and key presses.
///
/// The passage is first located in the field by its own words. From then on a reading counts only when everything
/// before and after the passage is unchanged, so an edit elsewhere in the field ends the observation without a result.
/// The last such reading is reported when the observation ends, and only if the user had finished typing it: either
/// every key press shows in it, or the text stood unchanged for the settle interval.
public struct CorrectionObservation: Sendable {
    public struct Limits: Equatable, Sendable {
        /// How long the passage is followed after insertion.
        public var window: TimeInterval = 60
        /// How much longer it is followed while the user is still typing when the window closes.
        public var windowExtension: TimeInterval = 10
        /// How long after insertion the passage may take to appear in the field. A paste lands a moment after it is
        /// confirmed.
        public var anchoringInterval: TimeInterval = 2
        /// A reading taken sooner than this after a key press may not show that key yet.
        public var keystrokeLatency: TimeInterval = 0.15
        /// How long the text must have stood unchanged, with no key pressed, to count as finished when the observation
        /// ends without a Return or a new dictation.
        public var settleInterval: TimeInterval = 1
        /// How long the field may be unreadable or unrecognizable before it counts as gone. Web views report an empty
        /// value for a moment while they redraw.
        public var lossInterval: TimeInterval = 1
        /// How long focus may be elsewhere before the user counts as having left the field.
        public var focusInterval: TimeInterval = 5
        /// The longest time from a Return to the field emptying for the two to be one act of sending.
        public var commitInterval: TimeInterval = 2
        /// Fields longer than this, in UTF-16 units, are not followed.
        public var maximumFieldLength = 50_000
        /// Unchanged text kept on each side of the passage, in UTF-16 units.
        public var contextLength = 160

        public init() {}
    }

    public enum Ending: String, Equatable, Sendable {
        /// Another dictation started, or text was about to be inserted again.
        case dictationStarted
        /// The user pressed Return and the field emptied, as when a message is sent.
        case committed
        /// The field emptied, vanished or changed outside the passage.
        case fieldLost
        case focusMoved
        case windowExpired
        /// The inserted text never appeared in the field as one unambiguous passage.
        case passageNotFound
    }

    public struct Conclusion: Equatable, Sendable {
        public let ending: Ending
        /// Nil when the passage is unchanged or the change cannot be trusted.
        public let edit: ObservedEdit?
        /// The passage as the user left it, when that is known to be their finished text: after a trusted edit, or
        /// unchanged when they sent it or let the whole window pass. Nil when they may still have meant to correct it.
        public let keptPassage: String?

        public init(ending: Ending, edit: ObservedEdit?, keptPassage: String? = nil) {
            self.ending = ending
            self.edit = edit
            self.keptPassage = keptPassage
        }
    }

    private struct Passage: Sendable {
        let prefix: String
        /// Without trailing whitespace, which web views add and remove on their own.
        let suffix: String
        let original: String
    }

    private struct State: Sendable {
        var edited: String
        var firstSeen: TimeInterval
        var lastSeen: TimeInterval
        /// The text stood unchanged for the settle interval after the last key press. It stays true when the user
        /// later edits another part of the field, which ends the observation but does not undo the correction.
        var hasSettled = false
    }

    private let inserted: String
    private let startedAt: TimeInterval
    private let limits: Limits
    private var passage: Passage?
    private var state: State?
    private var unrecognizedSince: TimeInterval?
    private var unfocusedSince: TimeInterval?
    private var lastEditKey: TimeInterval?
    private var lastCommitKey: TimeInterval?
    public private(set) var conclusion: Conclusion?

    /// Nil when `insertedText` holds no word or is longer than the field limit.
    public init?(insertedText: String, startedAt: TimeInterval, limits: Limits = Limits()) {
        let text = Self.normalized(insertedText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }), text.utf16.count <= limits.maximumFieldLength else { return nil }
        inserted = text
        self.startedAt = startedAt
        self.limits = limits
    }

    /// True once the passage has been located in the field.
    public var isFollowingPassage: Bool { passage != nil && conclusion == nil }

    /// Records a key press that reached the focused application. `isCommit` marks Return and Enter, which send a
    /// message in chat fields. Every other key may have changed the text.
    public mutating func keyPressed(isCommit: Bool, at time: TimeInterval) {
        guard conclusion == nil else { return }
        if isCommit { lastCommitKey = time } else { lastEditKey = time }
    }

    /// Takes one reading of the field. Returns the conclusion when this reading ends the observation.
    public mutating func record(_ reading: FieldReading, at time: TimeInterval) -> Conclusion? {
        if let conclusion { return conclusion }
        guard let passage else { return locatePassage(in: reading, at: time) }
        take(reading, passage: passage, at: time)
        if let since = unrecognizedSince, time - since >= limits.lossInterval { return finish(.fieldLost, at: time) }
        if let since = unfocusedSince, time - since >= limits.focusInterval { return finish(.focusMoved, at: time) }
        let elapsed = time - startedAt
        if elapsed >= limits.window {
            let isTyping = state.map { $0.edited != passage.original && !$0.hasSettled } ?? false
            if !isTyping || elapsed >= limits.window + limits.windowExtension { return finish(.windowExpired, at: time) }
        }
        return nil
    }

    /// Ends the observation because a dictation is starting. `reading` is a fresh reading of the field, or nil when
    /// none could be taken.
    public mutating func concludeForDictation(reading: FieldReading?, at time: TimeInterval) -> Conclusion {
        if let conclusion { return conclusion }
        guard let passage else { return finish(.passageNotFound, at: time) }
        if let reading { take(reading, passage: passage, at: time) }
        return finish(unrecognizedSince == nil ? .dictationStarted : .fieldLost, at: time)
    }

    // MARK: Readings

    private mutating func locatePassage(in reading: FieldReading, at time: TimeInterval) -> Conclusion? {
        if let value = reading.value, value.utf16.count <= limits.maximumFieldLength,
           let found = Self.locate(inserted, in: Self.normalized(value), insertionPoint: reading.insertionPoint) {
            passage = found
            state = State(edited: found.original, firstSeen: time, lastSeen: time)
            return nil
        }
        return time - startedAt >= limits.anchoringInterval ? finish(.passageNotFound, at: time) : nil
    }

    private mutating func take(_ reading: FieldReading, passage: Passage, at time: TimeInterval) {
        if reading.isFocused { unfocusedSince = nil } else if unfocusedSince == nil { unfocusedSince = time }
        guard let value = reading.value, value.utf16.count <= limits.maximumFieldLength,
              let edited = Self.editedPassage(passage, in: Self.normalized(value)) else {
            if unrecognizedSince == nil { unrecognizedSince = time }
            return
        }
        unrecognizedSince = nil
        var current = state?.edited == edited ? state! : State(edited: edited, firstSeen: time, lastSeen: time)
        current.lastSeen = time
        if time - max(current.firstSeen, lastEditKey ?? current.firstSeen) >= limits.settleInterval { current.hasSettled = true }
        state = current
    }

    private mutating func finish(_ ending: Ending, at time: TimeInterval) -> Conclusion {
        var ending = ending
        var edit: ObservedEdit?
        var keptPassage: String?
        if let passage, let state {
            if ending == .fieldLost, let commit = lastCommitKey, let lost = unrecognizedSince, commit >= lastEditKey ?? commit,
               commit <= lost, lost - commit <= limits.commitInterval {
                ending = .committed
            }
            let isFinished: Bool
            switch ending {
            case .dictationStarted, .committed:
                // The user acted on the text as it stood, so every key press must have had time to show in the reading.
                isFinished = lastEditKey.map { $0 <= state.lastSeen - limits.keystrokeLatency } ?? true
            case .fieldLost, .focusMoved, .windowExpired:
                isFinished = state.hasSettled
            case .passageNotFound:
                isFinished = false
            }
            if state.edited != passage.original {
                if isFinished {
                    edit = Self.edit(passage: passage, edited: state.edited, contextLength: limits.contextLength)
                    keptPassage = state.edited
                }
            } else if isFinished, ending == .committed || ending == .windowExpired {
                // Sending the text, or leaving it for the whole window, is a decision to keep it. Dictating again,
                // or moving away, is not: the user may come back to it.
                keptPassage = passage.original
            }
        }
        let result = Conclusion(ending: ending, edit: edit, keptPassage: keptPassage)
        conclusion = result
        return result
    }

    // MARK: Text

    /// Web views put no-break spaces where a plain space was typed. Each replacement keeps the UTF-16 length, so
    /// offsets stay valid.
    static func normalized(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { noBreakSpaces.contains($0) }) else { return text }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars { scalars.append(noBreakSpaces.contains(scalar) ? " " : scalar) }
        return String(scalars)
    }

    private static let noBreakSpaces: Set<Unicode.Scalar> = ["\u{00A0}", "\u{202F}", "\u{2007}"]

    private static func withoutTrailingWhitespace(_ text: String) -> String {
        var end = text.endIndex
        while end > text.startIndex, text[text.index(before: end)].isWhitespace { end = text.index(before: end) }
        return String(text[..<end])
    }

    /// Finds the inserted text in the field. It must stand between word boundaries. When it occurs more than once, only
    /// the occurrence that ends at the insertion point is accepted; otherwise the passage is ambiguous and nothing is
    /// followed.
    private static func locate(_ inserted: String, in value: String, insertionPoint: Int?) -> Passage? {
        let text = value as NSString
        var matches: [NSRange] = []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0, matches.count <= 16 {
            let found = text.range(of: inserted, options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            if isBounded(found, in: text) { matches.append(found) }
            search = NSRange(location: found.location + 1, length: text.length - found.location - 1)
        }
        guard !matches.isEmpty, matches.count <= 16 else { return nil }
        var chosen: NSRange?
        if let insertionPoint {
            let ending = matches.filter { (0...2).contains(insertionPoint - NSMaxRange($0)) }
            if ending.count == 1 { chosen = ending[0] }
        }
        if chosen == nil, matches.count == 1 { chosen = matches[0] }
        guard let range = chosen else { return nil }
        return Passage(
            prefix: text.substring(to: range.location),
            suffix: withoutTrailingWhitespace(text.substring(from: NSMaxRange(range))), original: inserted)
    }

    private static func isBounded(_ range: NSRange, in text: NSString) -> Bool {
        func isWordUnit(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(text.character(at: index)) else { return true }
            return CharacterSet.alphanumerics.contains(scalar)
        }
        if range.location > 0, isWordUnit(range.location - 1) { return false }
        if NSMaxRange(range) < text.length, isWordUnit(NSMaxRange(range)) { return false }
        return true
    }

    /// The text now standing where the passage was, or nil when the field no longer has the same text before and
    /// after it, or when the passage shrank or grew beyond what an edit of a few words explains.
    private static func editedPassage(_ passage: Passage, in value: String) -> String? {
        let text = withoutTrailingWhitespace(value) as NSString
        let prefix = passage.prefix as NSString, suffix = passage.suffix as NSString
        guard text.length >= prefix.length + suffix.length else { return nil }
        if prefix.length > 0, text.range(of: passage.prefix, options: [.literal, .anchored]).location == NSNotFound { return nil }
        if suffix.length > 0,
           text.range(of: passage.suffix, options: [.literal, .anchored, .backwards]).location == NSNotFound { return nil }
        let edited = text.substring(with: NSRange(location: prefix.length, length: text.length - prefix.length - suffix.length))
        let length = edited.utf16.count, original = passage.original.utf16.count
        guard edited.contains(where: { $0.isLetter || $0.isNumber }), length * 4 >= original, length <= original * 2 + 256
        else { return nil }
        return edited
    }

    private static func edit(passage: Passage, edited: String, contextLength: Int) -> ObservedEdit {
        let prefix = passage.prefix as NSString, suffix = passage.suffix as NSString
        var preceding = passage.prefix
        if prefix.length > contextLength {
            // Start at a word, never inside one.
            let tail = prefix.substring(from: prefix.rangeOfComposedCharacterSequence(at: prefix.length - contextLength).location)
            preceding = tail.firstIndex(where: \.isWhitespace).map { String(tail[$0...]) } ?? ""
        }
        var following = passage.suffix
        if suffix.length > contextLength {
            let head = suffix.substring(to: suffix.rangeOfComposedCharacterSequence(at: contextLength).location)
            following = head.lastIndex(where: \.isWhitespace).map { String(head[..<$0]) } ?? ""
        }
        return ObservedEdit(
            before: preceding + passage.original + following, after: preceding + edited + following,
            beginsField: preceding.count == passage.prefix.count)
    }
}
