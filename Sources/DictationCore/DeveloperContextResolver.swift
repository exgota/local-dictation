import Foundation

/// Finds the one developer repository the focused window belongs to, from what the window and its processes reveal
/// without asking another application for anything: the window's document path, paths in its title, and the working
/// directories of its descendant processes.
///
/// It fails closed. Two distinct repositories, as in a terminal with tabs in two projects or an editor with two
/// worktrees open, make the answer `.ambiguous`, and the dictation boosts no developer terms. Paths in folders that macOS
/// protects with a privacy prompt (Desktop, Documents, Downloads, iCloud Drive, other volumes) and the user's Library
/// are never examined, so resolving a repository can never raise such a prompt.
public struct DeveloperContextResolver: Sendable {
    public enum Resolution: Equatable, Sendable {
        case resolved(root: String)
        case ambiguous
        case unresolved
    }

    /// A path found in a window title.
    public enum PathHint: Equatable, Sendable {
        case absolute(String)
        /// The end of a path whose beginning the title elided with `…/` or `‥/`.
        case elidedSuffix(String)
    }

    public let homeDirectory: String
    /// Answers whether a directory holds a `.git` entry, a directory or a worktree file. Called only for paths outside
    /// protected locations.
    private let hasGitEntry: @Sendable (String) -> Bool

    public init(homeDirectory: String, hasGitEntry: @escaping @Sendable (String) -> Bool) {
        self.homeDirectory = Self.standardized(homeDirectory)
        self.hasGitEntry = hasGitEntry
    }

    /// True for paths whose reading could raise a privacy prompt or that hold other applications' private data.
    public static func isProtectedLocation(_ path: String, homeDirectory: String) -> Bool {
        let path = standardized(path), home = standardized(homeDirectory)
        if path.hasPrefix("/Volumes/") || path == "/Volumes" { return true }
        let protected = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public"]
            .map { home + "/" + $0 }
        return protected.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Paths written in a window title: absolute paths, paths under `~/`, and paths elided as `…/name` or `‥/name`.
    public static func pathHints(inTitle title: String, homeDirectory: String) -> [PathHint] {
        var hints: [PathHint] = []
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`()[]{}<>|,;"))
        for raw in title.components(separatedBy: separators) where !raw.isEmpty {
            var token = raw
            while let last = token.last, ":.".contains(last) { token.removeLast() }
            // "user@host:~/path" carries the path after the colon.
            if let colon = token.lastIndex(of: ":"), token[token.index(after: colon)...].first.map({ "/~…‥".contains($0) }) == true {
                token = String(token[token.index(after: colon)...])
            }
            if token.hasPrefix("…/") || token.hasPrefix("‥/") {
                let suffix = String(token.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !suffix.isEmpty { hints.append(.elidedSuffix(suffix)) }
            } else if token == "~" || token.hasPrefix("~/") {
                hints.append(.absolute(standardized(homeDirectory + token.dropFirst())))
            } else if token.hasPrefix("/"), token.count > 1 {
                hints.append(.absolute(standardized(token)))
            }
        }
        return hints
    }

    /// The nearest directory at or above `path` that holds `.git`, stopping below the home directory and the root. Nil
    /// for protected locations.
    public func repositoryRoot(containing path: String) -> String? {
        var current = Self.standardized(path)
        guard current.hasPrefix("/"), !Self.isProtectedLocation(current, homeDirectory: homeDirectory) else { return nil }
        while current != "/" && current != homeDirectory && !current.isEmpty {
            if hasGitEntry(current) { return current }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Resolves the repository. The window's own document and title paths decide first; an elided title path picks the
    /// process directories it names; otherwise every process directory votes. Two distinct repositories at any step
    /// make the answer ambiguous.
    public func resolve(documentPaths: [String], titles: [String], processDirectories: [String]) -> Resolution {
        let hints = titles.flatMap { Self.pathHints(inTitle: $0, homeDirectory: homeDirectory) }
        var direct = documentPaths.map(Self.standardized)
        var suffixes: [String] = []
        for hint in hints {
            switch hint {
            case .absolute(let path): direct.append(path)
            case .elidedSuffix(let suffix): suffixes.append(suffix)
            }
        }
        let directories = processDirectories.map(Self.standardized).filter { $0 != "/" && $0 != homeDirectory }
        if let decided = Self.decide(direct.compactMap(repositoryRoot(containing:))) { return decided }
        if !suffixes.isEmpty {
            let named = directories.filter { directory in suffixes.contains { directory.hasSuffix("/" + $0) } }
            if let decided = Self.decide(named.compactMap(repositoryRoot(containing:))) { return decided }
        }
        return Self.decide(directories.compactMap(repositoryRoot(containing:))) ?? .unresolved
    }

    private static func decide(_ roots: [String]) -> Resolution? {
        let distinct = Set(roots)
        if distinct.count == 1, let root = distinct.first { return .resolved(root: root) }
        return distinct.isEmpty ? nil : .ambiguous
    }

    /// The branch named by the contents of `.git/HEAD`. Nil for a detached head.
    public static func branchName(fromHead contents: String) -> String? {
        let line = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("ref:") else { return nil }
        let reference = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
        let prefix = "refs/heads/"
        guard reference.hasPrefix(prefix), reference.count > prefix.count else { return nil }
        return String(reference.dropFirst(prefix.count))
    }

    /// The git directory a worktree's `.git` file points to, resolved against the repository root.
    public static func gitDirectory(fromWorktreeFile contents: String, repositoryRoot: String) -> String? {
        let line = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("gitdir:") else { return nil }
        let path = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        return standardized(path.hasPrefix("/") ? path : repositoryRoot + "/" + path)
    }

    static func standardized(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        let standardized = (path as NSString).standardizingPath
        return standardized.count > 1 && standardized.hasSuffix("/") ? String(standardized.dropLast()) : standardized
    }
}

/// Which part of a long field's text the screen tier reads: about 800 characters before the insertion point and 200
/// after it. Ghostty reports its whole scrollback as the visible range, so for it the tail of the text is read instead.
public enum ContextTextWindow {
    public static let charactersBefore = 800
    public static let charactersAfter = 200

    /// The UTF-16 range to read, or nil when the field is empty.
    public static func range(characterCount: Int, selection: Range<Int>?, readsTail: Bool) -> Range<Int>? {
        guard characterCount > 0 else { return nil }
        let span = charactersBefore + charactersAfter
        guard !readsTail, let selection, selection.lowerBound >= 0, selection.upperBound <= characterCount else {
            return max(0, characterCount - span)..<characterCount
        }
        return max(0, selection.lowerBound - charactersBefore)..<min(characterCount, selection.upperBound + charactersAfter)
    }

    /// Bundle identifiers whose fields report a broken visible range.
    public static func readsTail(bundleIdentifier: String?) -> Bool {
        bundleIdentifier?.caseInsensitiveCompare("com.mitchellh.ghostty") == .orderedSame
    }
}
