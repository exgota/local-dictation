// Measures correction learning on recognizer output paired with human references.
//
// Usage: CorrectionLearningBenchmark PAIRS.jsonl [--fold NAME] [--confirmations N] [--word-list] [--report FILE.json]
//
// Each line of PAIRS.jsonl is {"clip_id", "slice", "system", "fold", "hypothesis", "reference", "terms"}: what one
// recognizer wrote for one clip, what a person says was spoken, and the hard terms of the clip. The benchmark plays
// every recognizer as one user's dictation history, in a fixed shuffled order. For each clip it applies the rules
// learned so far, lets a simulated user correct the result toward the reference, and passes that edit to
// `CorrectionExtractor` and `LearnedCorrections`, exactly as the app does. A rule that later removes word errors from
// another clip counts as a fix. One that adds word errors counts as harm.
//
// Four users are simulated, because people correct differently: one retypes everything, one fixes every replaced
// word, one fixes only the first, and one fixes only names and terms. An unguarded learner, which memorizes every
// replacement of one to three words, runs beside the real one as the upper bound on fixes and the reference for harm.
import AppKit
import TextProcessing

// MARK: Input

struct Pair: Decodable {
    let clip: String
    let slice: String
    let system: String
    let fold: String
    let hypothesis: String
    let reference: String
    let terms: [String]

    private enum CodingKeys: String, CodingKey {
        case clip = "clip_id", slice, system, fold, hypothesis, reference, terms
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}
let foldFilter = option("--fold")
let confirmations = option("--confirmations").flatMap(Int.init) ?? 1
let reportPath = option("--report")
/// The app asks the system spell checker which words are real. `--word-list` measures the fallback, which has only
/// the word list in /usr/share/dict.
let usesWordListOnly = arguments.firstIndex(of: "--word-list").map { arguments.remove(at: $0) } != nil
guard arguments.count == 1, let contents = FileManager.default.contents(atPath: arguments[0]) else {
    print("usage: CorrectionLearningBenchmark PAIRS.jsonl [--fold NAME] [--confirmations N] [--word-list] [--report FILE.json]")
    exit(2)
}
let decoder = JSONDecoder()
let pairs: [Pair] = contents.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Pair.self, from: Data($0)) }
    .filter { foldFilter == nil || $0.fold == foldFilter }
guard !pairs.isEmpty else { print("no pairs"); exit(2) }

/// The lexicon the app uses, or the system word list alone, which is what remains when the spell checker is absent.
let lexicon = usesWordListOnly ? WordLexicon.system : WordLexicon.spellChecked

// MARK: Words

/// Lowercase letters, digits and apostrophes of one written word. Two written words are the same word when their
/// keys are equal, so "Codex," and "codex" align.
func key(_ word: String) -> String {
    String(word.lowercased().replacingOccurrences(of: "’", with: "'").filter { $0.isLetter || $0.isNumber || $0 == "'" })
}

/// The words of a text as word error rate counts them: hyphens and slashes separate words, and punctuation is dropped.
func scoredWords(_ text: String) -> [String] {
    text.split(whereSeparator: { $0.isWhitespace || "-–—/".contains($0) }).map { key(String($0)) }.filter { !$0.isEmpty }
}

func written(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

enum Step { case same, replace, remove, insert }

/// Aligns two word sequences by edit distance and returns the steps from `first` to `second`.
func alignment(_ first: [String], _ second: [String]) -> [Step] {
    let rows = first.count + 1, columns = second.count + 1
    var cost = [Int](repeating: 0, count: rows * columns)
    for i in 0..<rows { cost[i * columns] = i }
    for j in 0..<columns { cost[j] = j }
    if first.count > 0, second.count > 0 {
        for i in 1..<rows {
            for j in 1..<columns {
                let change = cost[(i - 1) * columns + j - 1] + (first[i - 1] == second[j - 1] ? 0 : 1)
                cost[i * columns + j] = min(change, cost[(i - 1) * columns + j] + 1, cost[i * columns + j - 1] + 1)
            }
        }
    }
    var steps: [Step] = []
    var i = first.count, j = second.count
    while i > 0 || j > 0 {
        if i > 0, j > 0, first[i - 1] == second[j - 1], cost[i * columns + j] == cost[(i - 1) * columns + j - 1] {
            steps.append(.same); i -= 1; j -= 1
        } else if i > 0, j > 0, cost[i * columns + j] == cost[(i - 1) * columns + j - 1] + 1 {
            steps.append(.replace); i -= 1; j -= 1
        } else if i > 0, cost[i * columns + j] == cost[(i - 1) * columns + j] + 1 {
            steps.append(.remove); i -= 1
        } else {
            steps.append(.insert); j -= 1
        }
    }
    return steps.reversed()
}

func wordErrors(_ text: String, against reference: [String]) -> Int {
    alignment(scoredWords(text), reference).filter { if case .same = $0 { false } else { true } }.count
}

/// A run of words that differs between the recognizer's text and the reference.
struct Difference {
    var written: Range<Int>
    var reference: Range<Int>
}

func differences(_ writtenWords: [String], _ referenceWords: [String]) -> [Difference] {
    var result: [Difference] = []
    var i = 0, j = 0
    var open: Difference?
    for step in alignment(writtenWords.map(key), referenceWords.map(key)) {
        if case .same = step {
            if let difference = open { result.append(difference); open = nil }
            i += 1; j += 1
            continue
        }
        var difference = open ?? Difference(written: i..<i, reference: j..<j)
        switch step {
        case .replace: i += 1; j += 1
        case .remove: i += 1
        case .insert: j += 1
        case .same: break
        }
        difference.written = difference.written.lowerBound..<i
        difference.reference = difference.reference.lowerBound..<j
        open = difference
    }
    if let difference = open { result.append(difference) }
    return result
}

// MARK: Simulated users

enum User: String, CaseIterable {
    /// Retypes the passage until it reads like the reference, including punctuation and fillers.
    case thorough
    /// Fixes every replaced word and leaves missing and extra words alone.
    case everyReplacement
    /// Fixes the first replaced word and moves on.
    case firstReplacement
    /// Fixes only names and terms.
    case termsOnly
}

/// True when the reference side of a difference holds one of the clip's hard terms or a word written like a name.
func holdsTerm(_ words: ArraySlice<String>, terms: Set<String>, startsText: Bool) -> Bool {
    let phrase = " " + words.map(key).joined(separator: " ") + " "
    if terms.contains(where: { phrase.contains(" " + $0 + " ") }) { return true }
    for (offset, word) in words.enumerated() {
        let letters = word.filter(\.isLetter)
        guard let first = letters.first else { continue }
        if letters.dropFirst().contains(where: \.isUppercase) { return true }
        if first.isUppercase, !(offset == 0 && startsText), letters.count > 1, key(word) != "i" { return true }
    }
    return false
}

func correction(of text: String, toward reference: String, terms: Set<String>, by user: User) -> (after: String, offered: [Difference], words: ([String], [String])) {
    let writtenWords = written(text), referenceWords = written(reference)
    let all = differences(writtenWords, referenceWords)
    let replacements = all.filter { !$0.written.isEmpty && !$0.reference.isEmpty }
    let chosen: [Difference]
    switch user {
    case .thorough: return (reference, replacements, (writtenWords, referenceWords))
    case .everyReplacement: chosen = replacements
    case .firstReplacement: chosen = Array(replacements.prefix(1))
    case .termsOnly:
        chosen = replacements.filter { difference in
            let startsSentence = difference.reference.lowerBound == 0
                || (referenceWords[difference.reference.lowerBound - 1].last.map { ".!?".contains($0) } ?? false)
            return holdsTerm(referenceWords[difference.reference], terms: terms, startsText: startsSentence)
        }
    }
    var result: [String] = []
    var position = 0
    for difference in chosen {
        result += writtenWords[position..<difference.written.lowerBound]
        result += referenceWords[difference.reference]
        position = difference.written.upperBound
    }
    result += writtenWords[position...]
    return (result.joined(separator: " "), chosen, (writtenWords, referenceWords))
}

// MARK: Learners

protocol Learner {
    var name: String { get }
    var rules: VocabularyCorrections { get }
    mutating func learn(before: String, after: String, at date: Date) -> [CorrectionFinding]
}

struct GuardedLearner: Learner {
    let name = "guarded"
    var learned = LearnedCorrections()
    let confirmations: Int
    let lexicon: WordLexicon
    var retired = 0
    var declined = 0
    var rules: VocabularyCorrections { learned.activeVocabulary }

    mutating func learn(before: String, after: String, at date: Date) -> [CorrectionFinding] {
        let findings = before == after ? [] : CorrectionExtractor.findings(before: before, after: after, lexicon: lexicon)
        let summary = learned.record(findings, keptText: after, confirmationsRequired: confirmations, at: date)
        retired += summary.retired
        declined += summary.declined
        return findings
    }
}

/// Memorizes every replacement of one to three words after one observation, with no guard, no neighbor and no
/// undoing. The first spelling learned for a phrase is kept.
struct UnguardedLearner: Learner {
    let name = "unguarded"
    var rules = VocabularyCorrections()
    private var seen = Set<String>()

    mutating func learn(before: String, after: String, at date: Date) -> [CorrectionFinding] {
        for substitution in CorrectionExtractor.substitutions(before: before, after: after) {
            let mishearing = substitution.removed.joined(separator: " "), canonical = substitution.inserted.joined(separator: " ")
            guard mishearing.lowercased() != canonical.lowercased(), seen.insert(mishearing.lowercased()).inserted else { continue }
            rules = rules.adding(canonical: canonical, mishearing: mishearing)
        }
        return []
    }
}

// MARK: Simulation

struct Application: Encodable {
    var learner: String
    var user: String
    var system: String
    var clip: String
    var mishearing: String
    var canonical: String
    /// Word errors after the rule minus word errors before it. Negative is a fix.
    var change: Int
    var before: String
    var after: String
}

struct Miss: Encodable {
    var user: String
    var system: String
    var clip: String
    var removed: String
    var inserted: String
    var reason: String
}

struct Tally: Encodable {
    var dictations = 0
    var referenceWords = 0
    var errorsWithoutRules = 0
    var errorsWithRules = 0
    var fixes = 0
    var harms = 0
    var neutral = 0
    var fixedWords = 0
    var harmedWords = 0
    var rulesApplied = 0
    var rulesAwaitingConfirmation = 0
    var rulesRetired = 0
    var proposalsDeclined = 0
    var replacementsOffered = 0
    var candidates = 0
    var termReplacementsOffered = 0
    var termCandidates = 0
    var rejections: [String: Int] = [:]

    static func + (first: Tally, second: Tally) -> Tally {
        var sum = first
        sum.dictations += second.dictations
        sum.referenceWords += second.referenceWords
        sum.errorsWithoutRules += second.errorsWithoutRules
        sum.errorsWithRules += second.errorsWithRules
        sum.fixes += second.fixes
        sum.harms += second.harms
        sum.neutral += second.neutral
        sum.fixedWords += second.fixedWords
        sum.harmedWords += second.harmedWords
        sum.rulesApplied += second.rulesApplied
        sum.rulesAwaitingConfirmation += second.rulesAwaitingConfirmation
        sum.rulesRetired += second.rulesRetired
        sum.proposalsDeclined += second.proposalsDeclined
        sum.replacementsOffered += second.replacementsOffered
        sum.candidates += second.candidates
        sum.termReplacementsOffered += second.termReplacementsOffered
        sum.termCandidates += second.termCandidates
        sum.rejections.merge(second.rejections, uniquingKeysWith: +)
        return sum
    }
}

struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

/// The text around the first place where two texts differ.
func excerpt(_ first: String, _ second: String) -> (String, String) {
    let a = written(first), b = written(second)
    var start = 0
    while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
    func part(_ words: [String]) -> String { words[max(0, start - 4)..<min(words.count, start + 6)].joined(separator: " ") }
    return (part(a), part(b))
}

var applications: [Application] = []
var misses: [Miss] = []
var tallies: [String: Tally] = [:]
var finalRules: [String: [String: String]] = [:]
let start = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor func simulate<L: Learner>(_ learner: L, user: User, system: String, history: [Pair]) {
    var learner = learner
    var tally = Tally()
    for (index, pair) in history.enumerated() {
        let reference = scoredWords(pair.reference)
        let rules = learner.rules
        let inserted = rules.apply(to: pair.hypothesis)
        tally.dictations += 1
        tally.referenceWords += reference.count
        let errorsWithout = wordErrors(pair.hypothesis, against: reference)
        tally.errorsWithoutRules += errorsWithout
        tally.errorsWithRules += inserted == pair.hypothesis ? errorsWithout : wordErrors(inserted, against: reference)
        if inserted != pair.hypothesis {
            // One rule at a time, so each change is charged to the rule that made it.
            for entry in rules.corrections {
                let alone = VocabularyCorrections(corrections: [entry]).apply(to: pair.hypothesis)
                guard alone != pair.hypothesis else { continue }
                let change = wordErrors(alone, against: reference) - errorsWithout
                if change < 0 { tally.fixes += 1; tally.fixedWords -= change }
                else if change > 0 { tally.harms += 1; tally.harmedWords += change }
                else { tally.neutral += 1 }
                let (before, after) = excerpt(pair.hypothesis, alone)
                applications.append(Application(
                    learner: learner.name, user: user.rawValue, system: system, clip: pair.clip,
                    mishearing: entry.mishearings.joined(separator: " | "), canonical: entry.canonical, change: change,
                    before: before, after: after))
            }
        }
        let terms = Set(pair.terms.map { $0.split(separator: " ").map { key(String($0)) }.joined(separator: " ") })
        let corrected = correction(of: inserted, toward: pair.reference, terms: terms, by: user)
        let findings = learner.learn(before: inserted, after: corrected.after, at: start.addingTimeInterval(Double(index) * 1800))
        guard learner is GuardedLearner else { continue }
        tally.replacementsOffered += corrected.offered.count
        tally.candidates += findings.filter { $0.candidate != nil }.count
        for finding in findings {
            if case .failure(let rejection) = finding.assessment { tally.rejections[rejection.rawValue, default: 0] += 1 }
        }
        if user == .termsOnly {
            tally.termReplacementsOffered += corrected.offered.count
            tally.termCandidates += findings.filter { $0.candidate != nil }.count
            let (writtenWords, referenceWords) = corrected.words
            let reasons = Dictionary(findings.map { finding in
                let reason: String
                switch finding.assessment {
                case .success: reason = "learned"
                case .failure(let rejection): reason = rejection.rawValue
                }
                return (finding.substitution.removed.joined(separator: " ") + "\u{1F}" + finding.substitution.inserted.joined(separator: " "), reason)
            }, uniquingKeysWith: { first, _ in first })
            for difference in corrected.offered {
                let removed = writtenWords[difference.written].joined(separator: " ")
                let insertedWords = referenceWords[difference.reference].joined(separator: " ")
                let reason = reasons.first { pair in
                    let parts = pair.key.components(separatedBy: "\u{1F}")
                    return removed.contains(parts[0]) && insertedWords.contains(parts[1])
                }?.value ?? (findings.isEmpty ? "rewrite or more than three words" : "not a single replacement")
                if reason != "learned" {
                    misses.append(Miss(user: user.rawValue, system: system, clip: pair.clip, removed: removed, inserted: insertedWords, reason: reason))
                }
            }
        }
    }
    if let guarded = learner as? GuardedLearner {
        tally.rulesApplied = guarded.learned.corrections.filter(\.isActive).count
        tally.rulesAwaitingConfirmation = guarded.learned.corrections.count - tally.rulesApplied
        tally.rulesRetired = guarded.retired
        tally.proposalsDeclined = guarded.declined
    } else {
        tally.rulesApplied = learner.rules.corrections.reduce(0) { $0 + $1.mishearings.count }
    }
    let label = learner.name + "/" + user.rawValue
    tallies[label] = (tallies[label] ?? Tally()) + tally
    for entry in learner.rules.corrections {
        for mishearing in entry.mishearings { finalRules[label, default: [:]][mishearing] = entry.canonical }
    }
}

let systems = Set(pairs.map(\.system)).sorted()
for system in systems {
    var generator = Generator(state: 20261206)
    let history = pairs.filter { $0.system == system }.sorted { $0.clip < $1.clip }.shuffled(using: &generator)
    for user in User.allCases {
        simulate(GuardedLearner(confirmations: confirmations, lexicon: lexicon), user: user, system: system, history: history)
        simulate(UnguardedLearner(), user: user, system: system, history: history)
    }
}

// MARK: Correct text

/// Applies every rule a learner ended with to the references, which are correct text. Any word a rule changes there is
/// damage.
struct ReferenceDamage: Encodable {
    var learner: String
    var mishearing: String
    var canonical: String
    /// References in which the rule changes a word.
    var references: Int
    /// References in which it changes only spelling details that word error rate ignores: capitals, hyphens, spacing.
    var respelledReferences: Int
    var example: String
}

var damage: [ReferenceDamage] = []
var damagedReferences: [String: Int] = [:]
var respelledReferences: [String: Int] = [:]
let references = Dictionary(pairs.map { ($0.clip, $0.reference) }, uniquingKeysWith: { first, _ in first })
for (label, rules) in finalRules.sorted(by: { $0.key < $1.key }) {
    var damaged = Set<String>(), respelled = Set<String>()
    for (mishearing, canonical) in rules.sorted(by: { $0.key < $1.key }) {
        let rule = VocabularyCorrections(corrections: [.init(canonical: canonical, mishearings: [mishearing])])
        var count = 0, respellings = 0, example = ""
        for (clip, reference) in references where reference.range(of: mishearing, options: .caseInsensitive) != nil {
            let changed = rule.apply(to: reference)
            guard changed != reference else { continue }
            if scoredWords(changed) != scoredWords(reference) {
                count += 1
                damaged.insert(clip)
            } else {
                respellings += 1
                respelled.insert(clip)
            }
            if example.isEmpty { example = excerpt(reference, changed).0 + "  =>  " + excerpt(reference, changed).1 }
        }
        if count + respellings > 0 {
            damage.append(.init(learner: label, mishearing: mishearing, canonical: canonical, references: count,
                                respelledReferences: respellings, example: example))
        }
    }
    damagedReferences[label] = damaged.count
    respelledReferences[label] = respelled.count
}

// MARK: Report

func percent(_ part: Int, _ whole: Int) -> String {
    whole == 0 ? "n/a" : String(format: "%.1f%%", 100 * Double(part) / Double(whole))
}

print("pairs \(pairs.count), clips \(references.count), recognizers \(systems.count), fold \(foldFilter ?? "all"), confirmations \(confirmations), "
    + "real words from \(usesWordListOnly ? "the word list" : "the spell checker")")
print("")
print("| learner / user | rules | fixes | harms | neutral | harm share | word errors without → with rules | correct references: words changed | only respelled |")
print("|---|---|---|---|---|---|---|---|---|")
for (label, tally) in tallies.sorted(by: { $0.key < $1.key }) {
    print("| \(label) | \(tally.rulesApplied) | \(tally.fixes) | \(tally.harms) | \(tally.neutral) | \(percent(tally.harms, tally.fixes + tally.harms)) "
        + "| \(tally.errorsWithoutRules) → \(tally.errorsWithRules) | \(damagedReferences[label] ?? 0) of \(references.count) | \(respelledReferences[label] ?? 0) |")
}
print("")
print("| user | replacements offered | became candidates | fixes kept of the unguarded learner's | harms kept | awaiting confirmation | declined | retired |")
print("|---|---|---|---|---|---|---|---|")
for user in User.allCases {
    guard let guarded = tallies["guarded/" + user.rawValue], let unguarded = tallies["unguarded/" + user.rawValue] else { continue }
    print("| \(user.rawValue) | \(guarded.replacementsOffered) | \(guarded.candidates) (\(percent(guarded.candidates, guarded.replacementsOffered))) "
        + "| \(guarded.fixes) of \(unguarded.fixes) (\(percent(guarded.fixes, unguarded.fixes))) | \(guarded.harms) of \(unguarded.harms) "
        + "| \(guarded.rulesAwaitingConfirmation) | \(guarded.proposalsDeclined) | \(guarded.rulesRetired) |")
}
if let terms = tallies["guarded/termsOnly"] {
    print("")
    print("names and terms: \(terms.termCandidates) of \(terms.termReplacementsOffered) replacements became candidates (\(percent(terms.termCandidates, terms.termReplacementsOffered)))")
}
let rejections = tallies.filter { $0.key.hasPrefix("guarded/") }.values.reduce(into: [String: Int]()) { $0.merge($1.rejections, uniquingKeysWith: +) }
print("refused, all users: " + rejections.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))

if let reportPath {
    struct Report: Encodable {
        var tallies: [String: Tally]
        var applications: [Application]
        var misses: [Miss]
        var referenceDamage: [ReferenceDamage]
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let report = Report(tallies: tallies, applications: applications, misses: misses, referenceDamage: damage)
    try encoder.encode(report).write(to: URL(fileURLWithPath: reportPath))
    print("report: \(reportPath)")
}
