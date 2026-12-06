import Foundation

/// Validates structural cleanup against the ASR transcript. A rejection leaves the original available for insertion.
public enum StructuralCleanupValidator {
    public enum Rejection: String, Sendable {
        case empty, number, negation, unsupportedEdit, tooLong
    }

    public static func accepts(_ result: String, original: String) -> Bool {
        rejection(of: result, original: original) == nil
    }

    public static func rejection(of result: String, original: String) -> Rejection? {
        if result == original { return nil }
        let source = tokenize(removingListMarkers(from: original))
        let proposed = tokenize(removingListMarkers(from: result))
        guard max(source.count, proposed.count) <= 1024 else { return .tooLong }
        let fillers = removableFillers(in: source)
        if proposed.isEmpty {
            return source.indices.allSatisfy { fillers.contains($0) } && result.allSatisfy(\.isWhitespace) ? nil : .empty
        }

        let corrections = correctionJumps(in: source, fillers: fillers)
        let repeats = repeatedTokens(in: source)
        if aligns(source, with: proposed, fillers: fillers, repeats: repeats, corrections: corrections) { return nil }

        // Report a sensitive mismatch even when unrelated wording or unsupported formatting also changed.
        let numberValues = proposed.filter(\.isNumber).map(\.value)
        let sourceNumbers = source.filter(\.isNumber).map(\.value)
        if numberValues != sourceNumbers { return .number }
        let negations = proposed.filter(\.isNegation).map(\.value)
        if negations != source.filter(\.isNegation).map(\.value) { return .negation }
        return .unsupportedEdit
    }

    private enum Boundary: Int {
        case none, pause, sentence
    }

    private struct Token {
        let value: String
        let boundary: Boundary
        let isNumber: Bool

        init(_ value: String, boundary: Boundary = .none, isNumber: Bool = false) {
            self.value = value
            self.boundary = boundary
            self.isNumber = isNumber
        }

        var isNegation: Bool {
            StructuralCleanupValidator.negations.contains(value) || value.hasSuffix("n't")
        }

        var isProtected: Bool { isNumber || isNegation }

        func matches(_ proposed: Token) -> Bool {
            value == proposed.value || StructuralCleanupValidator.spokenSymbols[value] == proposed.value
        }
    }

    private static let negations: Set<String> = [
        "not", "no", "never", "none", "nothing", "nobody", "nowhere", "without", "neither", "nor", "¬",
    ]
    private static let negativeContractions = [
        "don't": "do", "doesn't": "does", "didn't": "did", "can't": "can", "cannot": "can",
        "couldn't": "could", "won't": "will", "wouldn't": "would", "shouldn't": "should",
        "isn't": "is", "aren't": "are", "wasn't": "was", "weren't": "were", "ain't": "ain",
        "hasn't": "has", "haven't": "have", "hadn't": "had", "mustn't": "must", "needn't": "need",
    ]
    private static let spokenSymbols = [
        "at": "@", "dot": ".", "period": ".", "slash": "/", "backslash": "\\",
        "underscore": "_", "hyphen": "-", "dash": "-", "plus": "+", "colon": ":",
        "equals": "=", "asterisk": "*", "hash": "#", "ampersand": "&",
    ]
    // Explicit equivalences avoid silently turning a phrase such as "the rapist" into "therapist".
    private static let compounds: Set<String> = [
        "backtick", "codebase", "codepoint", "docstring", "filename", "filepath", "firewall", "github",
        "gitlab", "hostname", "javascript", "keychain", "markdown", "namespace",
        "oauth", "openai", "passcode", "postgresql", "signup", "swiftui", "typescript", "username",
        "utf", "webhook", "webpage", "website", "workflow",
    ]
    private static let lexeme = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}])[+\-−]?[$€£][+\-−]?\p{Nd}+(?:,\p{Nd}{3}(?!\p{Nd}))*(?:\.\p{Nd}+)?|(?<![\p{L}\p{N}])[+\-−]\p{Nd}+(?:,\p{Nd}{3}(?!\p{Nd}))*(?:\.\p{Nd}+)?%?|\p{Nd}+(?:,\p{Nd}{3}(?!\p{Nd}))*(?:\.\p{Nd}+)?(?:st|nd|rd|th|%)?|\p{N}+|[\p{L}\p{M}]+(?:'[\p{L}\p{M}]+)*|(?<=[\p{L}\p{N}])[.:](?=[\p{L}\p{N}])|(?<=\p{N})[-–−](?=\p{N})|[-−](?=[ \t]+\S)|--(?=\p{L})|[@_/#\\+=<>%$€£&¬]|(?<=\S)\*(?=\S)"#)

    private static func tokenize(_ text: String) -> [Token] {
        let normalized = text.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: "’", with: "'")
        let input = normalized as NSString
        var previousEnd = 0
        var raw: [Token] = []
        for match in lexeme.matches(in: normalized, range: NSRange(location: 0, length: input.length)) {
            let gap = input.substring(with: NSRange(location: previousEnd, length: match.range.location - previousEnd))
            let boundary: Boundary
            if gap.contains(where: { ".?!;\r\n".contains($0) }) {
                boundary = .sentence
            } else if gap.contains(where: { ",:–—".contains($0) }) {
                boundary = .pause
            } else {
                boundary = .none
            }
            previousEnd = NSMaxRange(match.range)
            let word = input.substring(with: match.range)
            if let affirmative = negativeContractions[word] {
                raw.append(Token(affirmative, boundary: boundary))
                raw.append(Token("not"))
            } else {
                raw.append(Token(word, boundary: boundary))
            }
        }

        var tokens: [Token] = []
        var index = 0
        while index < raw.count {
            let token = raw[index]
            if let (number, end) = number(in: raw, at: index) {
                let previous = tokens.last?.value
                let value = previous.map(months.contains) == true && ordinalEndings.contains(String(number.suffix(2)))
                    ? String(number.dropLast(2)) : number
                tokens.append(Token(value, boundary: token.boundary, isNumber: true))
                index = end
            } else if index + 1 < raw.count, raw[index + 1].boundary == .none,
                      compounds.contains(token.value + raw[index + 1].value) {
                tokens.append(Token(token.value + raw[index + 1].value, boundary: token.boundary))
                index += 2
            } else {
                if token.value != "-" && token.value != "−" {
                    let isMagnitude = token.value == "hundred" || scales[token.value] != nil
                    tokens.append(Token(token.value, boundary: token.boundary, isNumber: isMagnitude))
                }
                index += 1
            }
        }
        return tokens
    }

    private static let numberedMarker = try! NSRegularExpression(pattern: #"^[ \t]*([1-9][0-9]{0,2})[.)][ \t]+(?=\S)"#)
    private static let bulletMarker = try! NSRegularExpression(pattern: #"^[ \t]*(?:[*•][ \t]+(?=\S)|-[ \t]+(?=[^\s\p{N}$€£]))"#)

    private static func removingListMarkers(from text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: .newlines)
        var start = 0
        while start < lines.count {
            var markers: [NSRange] = []
            var index = start
            // Only a sequence starting at 1 establishes that these digits are list markers.
            while index < lines.count {
                let line = lines[index] as NSString
                guard let match = numberedMarker.firstMatch(in: lines[index], range: NSRange(location: 0, length: line.length)),
                      line.substring(with: match.range(at: 1)) == String(markers.count + 1) else { break }
                markers.append(match.range)
                index += 1
            }
            if markers.count >= 2 {
                for (offset, range) in markers.enumerated() {
                    lines[start + offset] = (lines[start + offset] as NSString).substring(from: NSMaxRange(range))
                }
            }
            start = max(index, start + 1)
        }
        let bulletCount = lines.count { line in
            bulletMarker.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
        }
        return lines.map { line in
            guard let match = bulletMarker.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
                return line
            }
            let text = (line as NSString).substring(from: NSMaxRange(match.range))
            let firstWord = text.prefix(while: \.isLetter).lowercased()
            if bulletCount == 1, (line as NSString).substring(with: match.range).contains("-"),
               cardinals[firstWord] != nil || tens[firstWord] != nil || ordinals[firstWord] != nil {
                return line
            }
            return text
        }.joined(separator: "\n")
    }

    private static let smallNumbers = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven",
        "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    private static let cardinals = Dictionary(uniqueKeysWithValues: smallNumbers.enumerated().map { ($0.element, $0.offset) })
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    private static let scales = ["thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000, "trillion": 1_000_000_000_000]
    private static let ordinals = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14,
        "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19, "twentieth": 20,
        "thirtieth": 30, "fortieth": 40, "fiftieth": 50, "sixtieth": 60, "seventieth": 70, "eightieth": 80, "ninetieth": 90,
    ]
    private static let ordinalEndings: Set<String> = ["st", "nd", "rd", "th"]
    private static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december",
    ]
    private static let units = [
        "$": "usd", "dollar": "usd", "dollars": "usd", "€": "eur", "euro": "eur", "euros": "eur",
        "£": "gbp", "pound sterling": "gbp", "pounds sterling": "gbp", "%": "%", "percent": "%",
    ]

    private static func number(in tokens: [Token], at start: Int) -> (String, Int)? {
        func word(at index: Int) -> String {
            guard index < tokens.count, index == start || tokens[index].boundary == .none else { return "" }
            return tokens[index].value
        }

        var index = start
        var sign = ""
        if ["minus", "negative", "−", "-", "plus", "positive", "+"].contains(word(at: index)) {
            sign = ["minus", "negative", "−", "-"].contains(word(at: index)) ? "-" : "+"
            index += 1
        }
        let first = word(at: index)
        var value: String
        var unit: String?
        if first.contains(where: \.isNumber) {
            let literal = first.replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: "")
            let currency = literal.first(where: { "$€£".contains($0) })
            if let currency { unit = units[String(currency)] }
            if literal.hasSuffix("%") { unit = units["%"] }
            value = String(literal.filter { !"$€£%".contains($0) }.map { character in
                if character.isNumber, let digit = character.wholeNumberValue, (0...9).contains(digit),
                   character.unicodeScalars.allSatisfy({ $0.properties.numericType == .decimal }) {
                    return Character(String(digit))
                }
                return character
            })
            index += 1
        } else if let ordinal = ordinals[first] {
            value = String(ordinal) + ordinalSuffix(ordinal)
            index += 1
        } else {
            var total = 0
            var previousScale = Int.max
            while let (group, end, isOrdinal) = numberGroup(startingAt: index, word: word) {
                index = end
                if !isOrdinal, let scale = scales[word(at: index)], scale < previousScale, group > 0 {
                    total += group * scale
                    previousScale = scale
                    index += 1
                    if word(at: index) == "and", numberGroup(startingAt: index + 1, word: word) != nil {
                        index += 1
                    }
                } else {
                    total += group
                    if isOrdinal { return (sign + String(total) + ordinalSuffix(total), index) }
                    break
                }
            }
            guard index > start + (sign.isEmpty ? 0 : 1) else { return nil }
            value = String(total)
        }
        if word(at: index) == "point", !value.contains("."), unit == nil {
            var decimal = index + 1
            var digits = ""
            while let digit = cardinals[word(at: decimal)], digit < 10 {
                digits += String(digit)
                decimal += 1
            }
            if !digits.isEmpty {
                value += "." + digits
                index = decimal
            }
        }
        if unit == nil {
            if word(at: index + 1) == "sterling", let currency = units[word(at: index) + " sterling"] {
                unit = currency
                index += 2
            } else if let suffix = units[word(at: index)] {
                unit = suffix
                index += 1
            }
        }
        return (sign + value + (unit.map { ":" + $0 } ?? ""), index)
    }

    private static func numberGroup(startingAt start: Int, word: (Int) -> String) -> (Int, Int, Bool)? {
        var index = start
        var value = 0
        let leading = word(index) == "a" ? 1 : cardinals[word(index)]
        if let leading, (1...9).contains(leading), word(index + 1) == "hundred" {
            value = leading * 100
            index += 2
            if word(index) == "and", cardinals[word(index + 1)] != nil || tens[word(index + 1)] != nil || ordinals[word(index + 1)] != nil {
                index += 1
            }
        } else if word(index) == "a", scales[word(index + 1)] != nil {
            return (1, index + 1, false)
        }
        if let tensValue = tens[word(index)] {
            value += tensValue
            index += 1
            if let ordinal = ordinals[word(index)], ordinal < 10 { return (value + ordinal, index + 1, true) }
            if let digit = cardinals[word(index)], (1...9).contains(digit) {
                value += digit
                index += 1
            }
        } else if let ordinal = ordinals[word(index)] {
            return (value + ordinal, index + 1, true)
        } else if let small = cardinals[word(index)] {
            value += small
            index += 1
        }
        return index > start ? (value, index, false) : nil
    }

    private static func ordinalSuffix(_ value: Int) -> String {
        if (11...13).contains(value % 100) { return "th" }
        return [1: "st", 2: "nd", 3: "rd"][value % 10] ?? "th"
    }

    private static let hesitation: Set<String> = ["um", "uh", "uhm", "erm", "hmm"]
    private static let grammaticalDoubles: Set<String> = ["had", "that", "is", "was", "will", "can", "do", "did"]
    private static let determiners: Set<String> = ["a", "an", "the", "my", "your", "our", "his", "her", "their"]
    private static let strongCues = [
        ["actually", "no", "wait"], ["no", "wait", "make", "that"], ["actually", "make", "it"],
        ["actually", "scratch", "that"], ["sorry", "i", "mean"], ["no", "make", "that"],
        ["actually", "no"], ["sorry", "no"], ["no", "wait"], ["wait", "no"], ["scratch", "that"],
        ["make", "that"], ["i", "meant"], ["i", "mean"], ["or", "rather"], ["correction"],
    ]
    private static let weakCues: Set<String> = ["actually", "sorry", "rather"]

    private static func removableFillers(in tokens: [Token]) -> Set<Int> {
        Set(tokens.indices.filter { index in
            let token = tokens[index]
            if hesitation.contains(token.value) { return true }
            return token.value == "like" && (index == 0 || token.boundary != .none)
                && index + 1 < tokens.count && tokens[index + 1].boundary == .pause
        })
    }

    private static func repeatedTokens(in tokens: [Token]) -> [Int: [Int]] {
        var repeats: [Int: [Int]] = [:]
        for index in tokens.indices where tokens[index].boundary != .sentence {
            for length in 1...3 where index >= length && index + length <= tokens.count {
                if length == 1, grammaticalDoubles.contains(tokens[index].value) { continue }
                let earlier = tokens[(index - length)..<index]
                let later = tokens[index..<(index + length)]
                guard later.allSatisfy({ !$0.isProtected && $0.boundary != .sentence }),
                      earlier.map(\.value) == later.map(\.value) else { continue }
                repeats[index, default: []].append(length)
            }
        }
        return repeats
    }

    private static func correctionJumps(in tokens: [Token], fillers: Set<Int>) -> [Int: Set<Int>] {
        var jumps: [Int: Set<Int>] = [:]
        for cue in tokens.indices.reversed() where cue > 0 {
            let strong = strongCues.first { words in
                let end = cue + words.count
                return end <= tokens.count && tokens[cue..<end].map(\.value) == words
                    && tokens[(cue + 1)..<end].allSatisfy { $0.boundary != .sentence }
            }
            let following = cue + (strong?.count ?? 1)
            var numberReparandum: Int?
            if following < tokens.count, tokens[following].isNumber {
                for length in 0...2 where cue - length > 0 && following + length < tokens.count {
                    let start = cue - length - 1
                    let tail = tokens[(start + 1)..<cue]
                    if tokens[start].isNumber, tail.allSatisfy({ !$0.isProtected && $0.boundary == .none }),
                       tail.map(\.value) == tokens[(following + 1)..<(following + length + 1)].map(\.value) {
                        numberReparandum = start
                        break
                    }
                }
            }
            let numericCue = ["no", "wait"].contains(tokens[cue].value) && numberReparandum != nil
                && tokens[cue].boundary == .pause && tokens[following].boundary == .pause
            let weak = (weakCues.contains(tokens[cue].value) || numericCue)
                && (tokens[cue].boundary == .pause || numberReparandum != nil)
                && !(tokens[cue].value == "rather" && cue + 1 < tokens.count && tokens[cue + 1].value == "than")
                && !(tokens[cue].value == "sorry" && ["i", "am"].contains(tokens[cue - 1].value))
            guard strong != nil || weak else { continue }
            var replacement = following
            while fillers.contains(replacement) { replacement += 1 }
            guard replacement < tokens.count, !(strong == ["or", "rather"] && tokens[replacement].value == "than") else { continue }
            let destinations = (jumps[replacement] ?? []).union([replacement])

            for start in stride(from: cue - 1, through: 0, by: -1) {
                // Discourse markers such as "actually" also introduce asides. For sensitive
                // deletions require a less ambiguous cue or an immediate number-for-number repair.
                if strong == nil, tokens[start].isProtected, start != numberReparandum { break }
                jumps[start, default: []].formUnion(destinations)
                // The speaker may restart an immediately preceding phrase, including its determiner.
                for length in 1...3 where start >= length && replacement + length < tokens.count {
                    let earlier = tokens[(start - length)..<start]
                    let later = tokens[replacement..<(replacement + length)]
                    guard !later.contains(where: { $0.isProtected || $0.boundary == .sentence }),
                          earlier.last?.value == later.last?.value,
                          zip(earlier, later).allSatisfy({ old, new in
                              old.value == new.value || (determiners.contains(old.value) && determiners.contains(new.value))
                          }) else { continue }
                    jumps[start, default: []].insert(replacement + length)
                }
                if tokens[start].boundary != .none { break }
            }
        }
        return jumps
    }

    private static func isClockComponent(_ value: String, digits: ClosedRange<Int>, maximum: Int) -> Bool {
        digits.contains(value.count) && value.allSatisfy { $0.isASCII && $0.isNumber }
            && Int(value).map { $0 <= maximum } == true
    }

    private static func aligns(
        _ source: [Token], with proposed: [Token], fillers: Set<Int>, repeats: [Int: [Int]], corrections: [Int: Set<Int>]
    ) -> Bool {
        // A proposed position can have multiple valid source alignments around a repeated phrase.
        var reachable = Array(repeating: Set<Int>(), count: source.count + 1)
        reachable[0].insert(0)
        for index in source.indices where !reachable[index].isEmpty {
            for position in reachable[index] {
                if position < proposed.count, source[index].matches(proposed[position]) {
                    reachable[index + 1].insert(position + 1)
                }
                // A clock separator may join two preserved numbers, e.g. "7 30" to "7:30".
                if index + 1 < source.count, position + 2 < proposed.count, proposed[position + 1].value == ":",
                   source[index + 1].boundary == .none, source[index].isNumber, source[index + 1].isNumber,
                   source[index].value == proposed[position].value, source[index + 1].value == proposed[position + 2].value,
                   isClockComponent(source[index].value, digits: 1...2, maximum: 23),
                   isClockComponent(source[index + 1].value, digits: 2...2, maximum: 59) {
                    reachable[index + 2].insert(position + 3)
                }
                if fillers.contains(index) { reachable[index + 1].insert(position) }
                for length in repeats[index] ?? [] where position >= length {
                    let repeated = source[index..<(index + length)]
                    let retained = proposed[(position - length)..<position]
                    if zip(repeated, retained).allSatisfy({ $0.matches($1) }) {
                        reachable[index + length].insert(position)
                    }
                }
                for replacement in corrections[index] ?? [] where position < proposed.count {
                    // The first replacement token must survive. A cue is not permission to drop following words.
                    if source[replacement].matches(proposed[position]) {
                        reachable[replacement + 1].insert(position + 1)
                    }
                }
            }
        }
        return reachable[source.count].contains(proposed.count)
    }
}
