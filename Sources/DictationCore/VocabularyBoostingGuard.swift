import Foundation

/// Pure-logic vocabulary extraction and meaning-safety guardrails for acoustic CTC vocabulary boosting.
/// Keeps common English words out of ephemeral screen-harvested term lists and blocks any acoustic swap
/// that drops or mutates numbers or flips negation polarity.
public enum VocabularyEditSafetyGuard {
    private static let polarityTokens: Set<String> = [
        "no", "not", "never", "none",
        "can't", "cannot", "don't", "doesn't", "didn't",
        "won't", "wouldn't", "shouldn't", "couldn't",
        "isn't", "aren't", "wasn't", "weren't",
        "haven't", "hasn't", "hadn't",
        "online", "offline", "enable", "disable", "enabled", "disabled",
        "allow", "disallow", "include", "exclude", "included", "excluded",
        "increase", "decrease", "increased", "decreased",
        "true", "false",
    ]

    /// Returns true only when replacing `original` with `replacement` preserves all digit sequences
    /// and all negation / polarity tokens, and does not swallow words beside a close spelling.
    public static func isSafeReplacement(original: String, replacement: String) -> Bool {
        let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReplacement.isEmpty else { return false }

        if digitSequences(in: original) != digitSequences(in: trimmedReplacement) {
            return false
        }
        if polarityWords(in: original) != polarityWords(in: trimmedReplacement) {
            return false
        }
        // A CTC span can include a neighbour even when a single word already accounts for the entire
        // name ("customer team" -> "Kustomer"). Keep the original window in this ambiguous case.
        // Real compounds ("super base" -> "Supabase") still need both words to spell the term.
        let words = original.lowercased().split(whereSeparator: \.isWhitespace)
        if words.count > 1, !trimmedReplacement.contains(where: \.isWhitespace) {
            let term = trimmedReplacement.trimmingCharacters(in: .punctuationCharacters).lowercased()
            if term.count >= 4, words.contains(where: { word in
                let spelling = word.trimmingCharacters(in: .punctuationCharacters)
                return spelling.count == term.count && zip(spelling, term).filter { $0 != $1 }.count <= 1
            }) { return false }
        }
        return true
    }

    static func digitSequences(in text: String) -> [String] {
        text.split { !$0.isNumber }.map(String.init)
    }

    static func polarityWords(in text: String) -> Set<String> {
        let normalized = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .lowercased()
        let tokens = normalized.split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        return Set(tokens).intersection(polarityTokens)
    }
}

/// Extracts and ranks a capped list of high-signal ephemeral terms from screen/window text and repo paths.
/// Explicit user terms always keep priority; common English nouns harvested from UI chrome are filtered out
/// so they cannot trigger false CTC substitutions (e.g. "50 customers" -> "Customer", "API" -> "App").
public enum ContextVocabularyExtractor {
    /// The cap that won on the 772-clip held-out Gate 2 set.
    public static let defaultMaxTerms = 25

    static let commonWords: Set<String> = [
        "a", "about", "above", "account", "action", "actions", "active", "add", "address", "admin",
        "after", "all", "allow", "also", "always", "am", "an", "and", "any", "app", "application",
        "apply", "apps", "archive", "are", "area", "as", "ask", "at", "auto", "back", "bar", "base",
        "be", "because", "before", "being", "below", "best", "between", "billing", "body", "book",
        "both", "bottom", "branch", "browse", "budget", "build", "button", "by", "calendar", "call",
        "can", "cancel", "card", "case", "category", "center", "change", "changes", "channel", "charter",
        "chat", "check", "checklist", "clear", "click", "client", "close", "cloud", "code", "color",
        "column", "comment", "comments", "commit", "company", "compare", "complete", "computer", "config",
        "confirm", "connect", "contact", "content", "context", "continue", "control", "copy", "core",
        "cost", "count", "create", "current", "custom", "customer", "customers", "daily", "dark", "data",
        "date", "day", "days", "debug", "default", "delete", "delivery", "demo", "department", "deploy",
        "deployment", "description", "design", "desktop", "detail", "details", "device", "devices", "dialog",
        "did", "diff", "directory", "disable", "disabled", "display", "do", "doc", "docs", "document",
        "documentation", "done", "down", "download", "draft", "drive", "drop", "due", "edit", "editor",
        "email", "empty", "enable", "enabled", "end", "engine", "engineer", "engineering", "enter", "entry",
        "error", "errors", "event", "events", "every", "example", "exit", "expand", "export", "extension",
        "failed", "false", "fast", "feature", "feed", "feedback", "field", "file", "files", "filter",
        "final", "finance", "find", "finish", "first", "fix", "focus", "folder", "follow", "font", "footer",
        "for", "form", "format", "forward", "frame", "free", "friday", "from", "front", "full", "function",
        "general", "get", "global", "go", "good", "group", "guide", "handle", "has", "have", "header",
        "hello", "help", "here", "hey", "hi", "hide", "high", "history", "home", "host", "hour", "hours",
        "how", "icon", "id", "idea", "if", "image", "import", "in", "inbox", "include", "index", "info",
        "input", "insert", "install", "into", "is", "issue", "issues", "it", "item", "items", "job", "join",
        "just", "keep", "key", "keyboard", "keys", "label", "language", "large", "last", "launch", "layout",
        "left", "level", "library", "light", "like", "limit", "line", "link", "links", "list", "live",
        "load", "local", "lock", "log", "login", "logs", "long", "look", "low", "mail", "main", "make",
        "manage", "manager", "manual", "map", "mark", "market", "marketing", "match", "max", "may", "media",
        "medium", "meeting", "member", "memory", "menu", "merge", "message", "messages", "metric", "metrics",
        "min", "minute", "minutes", "mode", "model", "models", "monday", "month", "more", "most", "move",
        "my", "name", "names", "nav", "navigation", "need", "network", "new", "next", "no", "node", "none",
        "normal", "not", "note", "notes", "notice", "now", "number", "object", "of", "off", "offer", "office",
        "ok", "okay", "old", "on", "one", "only", "open", "option", "options", "or", "order", "other", "our",
        "out", "output", "over", "overview", "owner", "package", "page", "pages", "panel", "parent", "part",
        "pass", "password", "paste", "path", "pause", "pay", "payment", "pending", "people", "percent",
        "permission", "permissions", "person", "personal", "phase", "phone", "pick", "pin", "plan", "play",
        "please", "plugin", "point", "policy", "port", "portal", "post", "power", "preferences", "prefix",
        "press", "preview", "previous", "price", "pricing", "primary", "print", "privacy", "private",
        "process", "product", "production", "profile", "progress", "project", "projects", "prompt", "prompts",
        "public", "publish", "pull", "push", "quarter", "query", "question", "queue", "quick", "quiet",
        "quit", "range", "rate", "raw", "read", "ready", "real", "recent", "record", "recording", "redo",
        "refresh", "region", "release", "reload", "remind", "remove", "rename", "repair", "repeat", "replace",
        "reply", "report", "reports", "request", "required", "reset", "resolve", "resource", "response",
        "restart", "restore", "result", "results", "resume", "retry", "return", "review", "right", "role",
        "room", "root", "route", "row", "rows", "rule", "rules", "run", "runner", "running", "safe", "same",
        "sample", "saturday", "save", "scale", "schedule", "schema", "scope", "score", "screen", "script",
        "scroll", "search", "second", "seconds", "section", "secure", "security", "see", "select", "selected",
        "selection", "send", "sent", "server", "service", "session", "set", "setting", "settings", "setup",
        "share", "shared", "sheet", "shift", "short", "shortcut", "shortcuts", "should", "show", "side",
        "sidebar", "sign", "signal", "silence", "simple", "single", "site", "size", "skip", "sleep", "slice",
        "small", "so", "some", "sort", "sound", "source", "space", "speech", "speed", "split", "stage",
        "staging", "standard", "star", "start", "state", "status", "step", "steps", "stop", "storage",
        "store", "stream", "streaming", "string", "style", "submit", "success", "summary", "sunday",
        "support", "surface", "switch", "sync", "system", "tab", "table", "tabs", "tag", "tags", "take",
        "target", "task", "tasks", "team", "temp", "template", "term", "terminal", "terms", "test", "tests",
        "text", "than", "thank", "thanks", "that", "the", "their", "them", "theme", "then", "there", "these",
        "they", "this", "thread", "threads", "thursday", "time", "timeout", "timer", "title", "to", "today",
        "toggle", "token", "tokens", "tomorrow", "tool", "tools", "tooltip", "top", "total", "touch", "track",
        "traffic", "train", "training", "transcript", "tree", "trigger", "true", "try", "tuesday", "turn",
        "type", "ui", "undo", "unit", "unlock", "up", "update", "updates", "upload", "url", "us", "usage",
        "use", "user", "users", "using", "valid", "value", "values", "variable", "variant", "verify",
        "version", "video", "view", "views", "visible", "voice", "volume", "wait", "waiting", "warning",
        "was", "watch", "way", "we", "web", "wednesday", "week", "weekly", "weight", "welcome", "well",
        "were", "what", "when", "where", "which", "while", "who", "why", "width", "will", "window", "windows",
        "with", "within", "without", "word", "words", "work", "worker", "workspace", "worktree", "would",
        "write", "writing", "wrong", "year", "yes", "yet", "you", "your", "zero",
    ]

    /// Extracts up to `maxTerms` high-signal terms from explicit user terms + ephemeral screen/repo text.
    /// Explicit terms come first; screen terms are ranked by technical/proper-noun signal and deduplicated
    /// case-insensitively.
    public static func extract(
        explicitTerms: [String] = [],
        screenTexts: [String] = [],
        maxTerms: Int = defaultMaxTerms
    ) -> [String] {
        guard maxTerms > 0 else { return [] }
        var result: [String] = []
        var seenLower: Set<String> = []

        func appendIfNew(_ raw: String) {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, result.count < maxTerms else { return }
            let key = cleaned.lowercased()
            guard seenLower.insert(key).inserted else { return }
            result.append(cleaned)
        }

        for term in explicitTerms {
            appendIfNew(term)
        }
        guard result.count < maxTerms else { return result }

        // Score candidate tokens from ephemeral screen / repo text.
        var scores: [String: (canonical: String, score: Int, order: Int)] = [:]
        var nextOrder = 0

        for text in screenTexts {
            for rawToken in tokenize(text) {
                guard let score = signalScore(for: rawToken) else { continue }
                let key = rawToken.lowercased()
                if let existing = scores[key] {
                    let bestCanonical = prefers(rawToken, over: existing.canonical) ? rawToken : existing.canonical
                    scores[key] = (bestCanonical, max(existing.score, score) + 1, existing.order)
                } else {
                    scores[key] = (rawToken, score, nextOrder)
                    nextOrder += 1
                }
            }
        }

        let ranked = scores.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }
        for entry in ranked {
            if result.count >= maxTerms { break }
            appendIfNew(entry.canonical)
        }
        return result
    }

    private static func tokenize(_ text: String) -> [String] {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_./-"))
        var tokens: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if allowed.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(trimEdgePunctuation(current))
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(trimEdgePunctuation(current))
        }
        return tokens.filter { !$0.isEmpty }
    }

    static func trimEdgePunctuation(_ token: String) -> String {
        var result = token
        while let first = result.first, first == "." || first == "-" || first == "_" {
            result.removeFirst()
        }
        while let last = result.last, last == "." || last == "-" || last == "_" || last == "/" {
            result.removeLast()
        }
        return result
    }

    static func signalScore(for token: String) -> Int? {
        guard token.count >= 2, token.count <= 48 else { return nil }
        guard token.contains(where: \.isLetter) else { return nil }
        // Ignore pure URLs/paths with too many slashes or hex hashes.
        if token.filter({ $0 == "/" }).count > 2 { return nil }
        let lower = token.lowercased()
        if commonWords.contains(lower) { return nil }

        let hasInternalCase = hasCamelOrPascalCase(token)
        let hasCodePunctuation = token.contains("_") || token.contains(".") || token.hasPrefix("/")
        let isAcronym = token.count >= 2 && token.count <= 6 && token.allSatisfy { $0.isUppercase || $0.isNumber }
        let startsUpper = token.first?.isUppercase == true

        if hasCodePunctuation { return 10 }
        if hasInternalCase { return 9 }
        if isAcronym { return 7 }
        // Single capitalized word not in common English list (e.g. proper nouns like Vorrel, Supabase, Kioxia).
        if startsUpper && token.count >= 3 { return 5 }
        return nil
    }

    static func hasCamelOrPascalCase(_ token: String) -> Bool {
        let chars = Array(token)
        guard chars.count >= 3 else { return false }
        var seenLower = false
        for index in 1..<chars.count {
            if chars[index - 1].isLowercase { seenLower = true }
            if seenLower && chars[index].isUppercase { return true }
        }
        return false
    }

    static func prefers(_ candidate: String, over existing: String) -> Bool {
        let candidateUpper = candidate.filter(\.isUppercase).count
        let existingUpper = existing.filter(\.isUppercase).count
        return candidateUpper > existingUpper
    }
}
