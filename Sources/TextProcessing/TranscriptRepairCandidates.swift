import Foundation

/// All offsets address the original transcript in UTF-16. The model can select identifiers only.
public struct TranscriptRepairCandidate: Encodable, Sendable {
    public let id: Int
    public let utf16Location: Int
    public let utf16Length: Int
    public let original: String
    public let replacement: String

    var range: NSRange { NSRange(location: utf16Location, length: utf16Length) }
}

public enum TranscriptRepairCandidates {
    private static let token = try! NSRegularExpression(pattern: #"/?[\p{L}\p{N}]+(?:[._/-][\p{L}\p{N}]+)*"#)
    private static let acronym = try! NSRegularExpression(
        pattern: #"(?i)(?<![\w.])(?:[a-z]\.[ \t]*){2,}[a-z]\.?(?!\w)|(?i:(?<!\w)(?:[a-z][ \t]+){2,}[a-z](?!\w))"#)
    private static let duplicate = try! NSRegularExpression(pattern: #"(?i)\b([\p{L}]+)[ \t]+\1\b"#)
    static let grammaticalDoubles: Set<String> = ["that", "had", "is"]

    static func inflectionOnly(_ first: String, _ second: String) -> Bool {
        let (short, long) = first.count < second.count ? (first, second) : (second, first)
        guard short != long else { return false }
        if ["s", "es", "ed", "ing"].contains(where: { short + $0 == long }) { return true }
        if short.hasSuffix("e"), short.dropLast() + "ing" == long || short + "d" == long { return true }
        return short.hasSuffix("y") && short.dropLast() + "ies" == long
    }

    private static let spokenSeparators = ["dot": ".", "underscore": "_", "slash": "/", "dash": "-"]

    public static func propose(for request: TranscriptRepairRequest) -> [TranscriptRepairCandidate] {
        let source = request.text as NSString
        let entire = NSRange(location: 0, length: source.length)
        var proposals: [TranscriptRepairCandidate] = []
        func propose(_ range: NSRange, _ replacement: String) {
            let original = source.substring(with: range)
            guard original != replacement else { return }
            proposals.append(.init(id: proposals.count, utf16Location: range.location, utf16Length: range.length,
                                   original: original, replacement: replacement))
        }
        for match in acronym.matches(in: request.text, range: entire) {
            propose(match.range, source.substring(with: match.range).filter(\.isLetter).uppercased())
        }
        for match in duplicate.matches(in: request.text, range: entire) {
            let word = source.substring(with: match.range(at: 1))
            if !grammaticalDoubles.contains(word.lowercased()) { propose(match.range, word) }
        }

        // Index exact spellings and user-provided pronunciations. Ambiguous spellings get no proposal.
        var spellings: [String: Set<String>] = [:]
        func index(_ spelling: String, as term: String) {
            let key = normalized(spelling)
            if !key.isEmpty { spellings[key, default: []].insert(term) }
        }
        for term in request.glossary { index(term, as: term) }
        let canonicalTerms = Set(request.glossary)
        for entry in request.vocabulary.corrections {
            let term = entry.canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard canonicalTerms.contains(term) else { continue }
            for alias in entry.mishearings { index(alias, as: term) }
        }
        guard let longest = spellings.keys.map(\.count).max() else { return proposals }
        // Index deletions to find single-letter phonetic variants without scanning the glossary for every span.
        var deletionIndex: [String: Set<String>] = [:]
        for key in spellings.keys where key.count >= 5 && key.count <= 64 {
            for short in deletions(of: key) { deletionIndex[short, default: []].insert(key) }
        }

        let words = token.matches(in: request.text, range: entire)
        for start in words.indices {
            if Task.isCancelled { return [] }
            var joined = ""
            var hasSingleLetter = false
            var end = start
            while end < words.count {
                if Task.isCancelled { return [] }
                let range = words[end].range
                if end > start {
                    let gap = NSRange(location: NSMaxRange(words[end - 1].range), length: range.location - NSMaxRange(words[end - 1].range))
                    guard source.substring(with: gap).allSatisfy({ $0 == " " || $0 == "\t" }) else { break }
                }
                let word = source.substring(with: range).lowercased()
                hasSingleLetter = hasSingleLetter || word.count == 1
                joined += spokenSeparators[word] ?? word
                guard joined.count <= longest + 1 else { break }
                let whole = NSUnionRange(words[start].range, range)
                let original = source.substring(with: whole)
                var terms = spellings[joined] ?? []
                // Never drop a one-letter word to produce a glossary hit, e.g. "a whisper" -> "Whisper".
                if terms.isEmpty && !hasSingleLetter && joined.count >= 5 && joined.count <= 64 {
                    var near = deletionIndex[joined] ?? []
                    for short in deletions(of: joined) {
                        if spellings[short] != nil { near.insert(short) }
                        // Equal-length words sharing a deletion must actually differ at only one position.
                        for key in deletionIndex[short] ?? [] where zip(joined, key).filter({ $0 != $1 }).count == 1 {
                            near.insert(key)
                        }
                    }
                    for key in near where !inflectionOnly(joined, key) { terms.formUnion(spellings[key] ?? []) }
                }
                if terms.count == 1, let term = terms.first,
                   !(original.allSatisfy(\.isLetter) && original.caseInsensitiveCompare(term) == .orderedSame) {
                    propose(whole, term)
                }
                end += 1
            }
        }
        return proposals
    }

    private static func normalized(_ spelling: String) -> String {
        spelling.lowercased().split(whereSeparator: \.isWhitespace).map { spokenSeparators[String($0)] ?? String($0) }.joined()
    }

    private static func deletions(of value: String) -> Set<String> {
        Set(value.indices.map { index in
            var shorter = value
            shorter.remove(at: index)
            return shorter
        })
    }

    /// Any duplicate/unknown ID, overlap, stale span or invalid character boundary rejects the entire response.
    public static func applying(_ approvedIDs: [Int], from candidates: [TranscriptRepairCandidate], to text: String) -> String? {
        guard Set(approvedIDs).count == approvedIDs.count else { return nil }
        var selected: [TranscriptRepairCandidate] = []
        for id in approvedIDs {
            guard candidates.indices.contains(id), candidates[id].id == id else { return nil }
            selected.append(candidates[id])
        }
        let result = NSMutableString(string: text)
        var upperBound = result.length
        for candidate in selected.sorted(by: { $0.utf16Location > $1.utf16Location }) {
            let range = candidate.range
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= upperBound,
                  let slice = Range(range, in: text), text[slice].utf16.elementsEqual(candidate.original.utf16) else { return nil }
            result.replaceCharacters(in: range, with: candidate.replacement)
            upperBound = range.location
        }
        return result as String
    }
}
