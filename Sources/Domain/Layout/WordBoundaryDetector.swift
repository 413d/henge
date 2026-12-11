import Foundation

public struct WordBoundary: Equatable {
    public let text: String
    public let range: Range<Int>

    public init(text: String, range: Range<Int>) {
        self.text = text
        self.range = range
    }
}

public protocol WordBoundaryDetecting: Sendable {
    func detect(in text: String, caretOffset: Int) -> WordBoundary?
}

public struct DefaultWordBoundaryDetector: WordBoundaryDetecting {
    /// Maximum number of delimiter characters scanned on each side of the caret
    /// when searching for a nearby word. Once inside a word-character run,
    /// scanning continues past this window without truncation.
    static let windowSize = 256

    private let mapper: LayoutMapping
    private let classifier: WrongLayoutClassifier

    public init(
        mapper: LayoutMapping? = nil,
        classifier: WrongLayoutClassifier = WrongLayoutClassifier()
    ) {
        self.mapper = mapper ?? FallbackANSILayoutMapping()
        self.classifier = classifier
    }

    public func detect(in text: String, caretOffset: Int) -> WordBoundary? {
        guard !text.isEmpty else {
            return nil
        }

        let chars = Array(text)
        let safeOffset = min(max(caretOffset, 0), chars.count)

        let anchorOffset: Int?
        if safeOffset < chars.count && isWordCharacter(chars[safeOffset]) {
            anchorOffset = safeOffset
        } else {
            anchorOffset = findNearbyWordCharacter(in: chars, from: safeOffset, direction: .backward)
                ?? findNearbyWordCharacter(in: chars, from: safeOffset, direction: .forward)
        }

        guard let anchorOffset,
              let anchorToken = extractSingleToken(in: chars, around: anchorOffset) else {
            return nil
        }

        return expandPhrase(around: anchorToken, in: chars)
    }

    // MARK: - Anchor Search

    private enum SearchDirection {
        case backward
        case forward
    }

    private func findNearbyWordCharacter(
        in chars: [Character],
        from offset: Int,
        direction: SearchDirection
    ) -> Int? {
        var cursor = offset

        for _ in 0..<Self.windowSize {
            switch direction {
            case .backward:
                guard cursor > 0 else { return nil }
                cursor -= 1
                if isWordCharacter(chars[cursor]) {
                    return cursor
                }
            case .forward:
                guard cursor < chars.count else { return nil }
                if isWordCharacter(chars[cursor]) {
                    return cursor
                }
                cursor += 1
            }
        }

        return nil
    }

    // MARK: - Single Token Extraction

    private struct Token {
        let text: String
        let range: Range<Int>
    }

    private func extractSingleToken(in chars: [Character], around offset: Int) -> Token? {
        guard offset >= 0, offset < chars.count else { return nil }

        var start = offset
        while start > 0 && isTokenMember(chars, at: start - 1) {
            start -= 1
        }

        var end = offset + 1
        while end < chars.count && isTokenMember(chars, at: end) {
            end += 1
        }

        return trimTokenEdges(in: chars, start: start, end: end)
    }

    private func trimTokenEdges(in chars: [Character], start: Int, end: Int) -> Token? {
        var s = start
        var e = end

        // Strip balanced outer quotes/brackets (e.g. "ghbdtn", 'hello', “word”, [word], (word)).
        while e - s >= 2, Self.isMatchingOuterWrapper(chars[s], chars[e - 1]) {
            s += 1
            e -= 1
        }

        // Strip leading non-word punctuation unless it is a single layout-letter key directly before an ASCII letter.
        while s < e && !isWordCharacter(chars[s]) {
            let ch = chars[s]
            let nextIsAsciiLetter = (s + 1 < e) && chars[s + 1].isASCII && chars[s + 1].isLetter
            let prevIsSamePunct = (s > start) && chars[s - 1] == ch
            if nextIsAsciiLetter && !prevIsSamePunct && mapper.isTargetLetterKey(ch, from: .english, to: .russian) {
                break
            }
            s += 1
        }

        // Strip trailing non-word punctuation unless mapWithContext turns it into a Russian letter
        // (e.g. [kt,, k.,k., cvt[, fkj', to`), while still stripping newly exposed balanced outer wrappers.
        while s < e && !isWordCharacter(chars[e - 1]) {
            let ch = chars[e - 1]
            if e - s >= 2, Self.isMatchingOuterWrapper(chars[s], ch) {
                s += 1
                e -= 1
                continue
            }
            let isLowercaseClosingDoubleQuote = (ch == "\"" || ch == "\u{201D}") && {
                let letters = chars[s..<(e - 1)].filter(\.isLetter)
                return !letters.isEmpty && !letters.allSatisfy(\.isUppercase)
            }()
            if !isLowercaseClosingDoubleQuote,
               mapper.isTargetLetterKey(ch, from: .english, to: .russian) {
                let candidate = String(chars[s..<e])
                let mapped = mapper.map(text: candidate, from: .english, to: .russian)
                if mapped.last?.isLetter == true {
                    break
                }
            }
            e -= 1
        }

        guard s < e else { return nil }
        return Token(text: String(chars[s..<e]), range: s..<e)
    }

    // MARK: - Same-Line Phrase Expansion

    private func expandPhrase(around anchor: Token, in chars: [Character]) -> WordBoundary {
        let layoutDetector = MajorityLayoutDetector()
        guard let sourceLayout = layoutDetector.detect(anchor.text).layout else {
            return WordBoundary(text: anchor.text, range: anchor.range)
        }

        let anchorLetters = anchor.text.filter(\.isLetter)
        let allowAllCaps = anchorLetters.count >= 2 && anchorLetters.allSatisfy(\.isUppercase)
        let anchorIsWrongLayout = classifier.isWrongLayoutToken(
            anchor.text,
            sourceLayout: sourceLayout,
            mapper: mapper,
            allowAllCaps: allowAllCaps
        )

        var phraseStart = anchor.range.lowerBound
        var phraseEnd = anchor.range.upperBound

        // Expand backward across qualifying wrong-layout tokens on the same line.
        var scanStart = phraseStart
        while let candidate = findPreviousCandidate(before: scanStart, in: chars, sourceLayout: sourceLayout) {
            if candidate.isBridgeOnly {
                // Only include a bridge token (digits, '-', standalone ';'/',' particle)
                // if a real wrong-layout token precedes it on the same line.
                guard let beforeBridge = findPreviousCandidate(
                    before: candidate.token.range.lowerBound,
                    in: chars,
                    sourceLayout: sourceLayout
                ),
                !beforeBridge.isBridgeOnly,
                qualifiesForPhrase(beforeBridge.token, sourceLayout: sourceLayout, allowAllCaps: allowAllCaps) else {
                    break
                }
                phraseStart = beforeBridge.token.range.lowerBound
                scanStart = phraseStart
                continue
            }

            guard qualifiesForPhrase(candidate.token, sourceLayout: sourceLayout, allowAllCaps: allowAllCaps) else {
                break
            }
            phraseStart = candidate.token.range.lowerBound
            scanStart = phraseStart
        }

        // Expand forward only when the anchor itself looks like wrong-layout text.
        if anchorIsWrongLayout {
            var scanEnd = phraseEnd
            while let candidate = findNextCandidate(after: scanEnd, in: chars, sourceLayout: sourceLayout) {
                if candidate.isBridgeOnly {
                    guard let afterBridge = findNextCandidate(
                        after: candidate.token.range.upperBound,
                        in: chars,
                        sourceLayout: sourceLayout
                    ),
                    !afterBridge.isBridgeOnly,
                    qualifiesForPhrase(afterBridge.token, sourceLayout: sourceLayout, allowAllCaps: allowAllCaps) else {
                        break
                    }
                    phraseEnd = afterBridge.token.range.upperBound
                    scanEnd = phraseEnd
                    continue
                }

                guard qualifiesForPhrase(candidate.token, sourceLayout: sourceLayout, allowAllCaps: allowAllCaps) else {
                    break
                }
                phraseEnd = candidate.token.range.upperBound
                scanEnd = phraseEnd
            }
        }

        // Include trailing punctuation only if layout mapping transforms it into a different character (e.g. '&' -> '?').
        if anchorIsWrongLayout || phraseStart < anchor.range.lowerBound || phraseEnd > anchor.range.upperBound {
            phraseEnd = absorbTransformedTrailingPunctuation(
                in: chars,
                phraseStart: phraseStart,
                phraseEnd: phraseEnd,
                sourceLayout: sourceLayout
            )
        }

        while phraseEnd - phraseStart >= 2,
              Self.isMatchingOuterWrapper(chars[phraseStart], chars[phraseEnd - 1]) {
            phraseStart += 1
            phraseEnd -= 1
        }
        if phraseStart < phraseEnd,
           Self.hasMatchingOuterCloserAfterPhraseEnd(opening: chars[phraseStart], in: chars, from: phraseEnd) {
            phraseStart += 1
        }

        let phraseText = String(chars[phraseStart..<phraseEnd])
        return WordBoundary(text: phraseText, range: phraseStart..<phraseEnd)
    }

    private struct Candidate {
        let token: Token
        let isBridgeOnly: Bool
    }

    private func findPreviousCandidate(
        before offset: Int,
        in chars: [Character],
        sourceLayout: Layout
    ) -> Candidate? {
        var cursor = offset
        var separatorChars: [Character] = []

        while cursor > 0 {
            let prev = chars[cursor - 1]
            if Self.isLineBreak(prev) {
                return nil
            }
            if isWordCharacter(prev) {
                break
            }
            if isStandaloneLayoutParticle(in: chars, at: cursor - 1, sourceLayout: sourceLayout),
               separatorChars.allSatisfy({ $0 == " " || $0 == "\t" }) {
                let particle = Token(text: String(prev), range: (cursor - 1)..<cursor)
                return Candidate(token: particle, isBridgeOnly: true)
            }
            guard isAllowedPhraseSeparatorChar(prev) else {
                return nil
            }
            separatorChars.append(prev)
            cursor -= 1
        }

        guard cursor > 0 else { return nil }
        let separator = String(separatorChars.reversed())
        if separator.contains("://") {
            return nil
        }

        guard let token = extractSingleToken(in: chars, around: cursor - 1) else {
            return nil
        }
        // Ensure there are no disallowed characters between token end and original offset.
        if token.range.upperBound < offset {
            let between = chars[token.range.upperBound..<offset]
            if between.contains(where: { Self.isLineBreak($0) || !isAllowedPhraseSeparatorChar($0) }) {
                return nil
            }
            if String(between).contains("://") {
                return nil
            }
        }

        let bridgeOnly = isNeutralBridgeToken(token.text)
        return Candidate(token: token, isBridgeOnly: bridgeOnly)
    }

    private func findNextCandidate(
        after offset: Int,
        in chars: [Character],
        sourceLayout: Layout
    ) -> Candidate? {
        var cursor = offset
        var separatorChars: [Character] = []

        while cursor < chars.count {
            let curr = chars[cursor]
            if Self.isLineBreak(curr) {
                return nil
            }
            if isWordCharacter(curr) {
                break
            }
            if isStandaloneLayoutParticle(in: chars, at: cursor, sourceLayout: sourceLayout),
               separatorChars.allSatisfy({ $0 == " " || $0 == "\t" }) {
                let particle = Token(text: String(curr), range: cursor..<(cursor + 1))
                return Candidate(token: particle, isBridgeOnly: true)
            }
            guard isAllowedPhraseSeparatorChar(curr) else {
                return nil
            }
            separatorChars.append(curr)
            cursor += 1
        }

        guard cursor < chars.count else { return nil }
        let separator = String(separatorChars)
        if separator.contains("://") {
            return nil
        }

        guard let token = extractSingleToken(in: chars, around: cursor) else {
            return nil
        }
        if token.range.lowerBound > offset {
            let between = chars[offset..<token.range.lowerBound]
            if between.contains(where: { Self.isLineBreak($0) || !isAllowedPhraseSeparatorChar($0) }) {
                return nil
            }
            if String(between).contains("://") {
                return nil
            }
        }

        let bridgeOnly = isNeutralBridgeToken(token.text)
        return Candidate(token: token, isBridgeOnly: bridgeOnly)
    }

    private func qualifiesForPhrase(_ token: Token, sourceLayout: Layout, allowAllCaps: Bool) -> Bool {
        let layoutDetector = MajorityLayoutDetector()
        if let tokenLayout = layoutDetector.detect(token.text).layout, tokenLayout != sourceLayout {
            return false
        }
        return classifier.isWrongLayoutToken(
            token.text,
            sourceLayout: sourceLayout,
            mapper: mapper,
            allowAllCaps: allowAllCaps
        )
    }

    private func absorbTransformedTrailingPunctuation(
        in chars: [Character],
        phraseStart: Int,
        phraseEnd: Int,
        sourceLayout: Layout
    ) -> Int {
        guard phraseEnd < chars.count else { return phraseEnd }
        let next = chars[phraseEnd]
        guard !Self.isLineBreak(next), !next.isWhitespace, !isWordCharacter(next) else {
            return phraseEnd
        }

        // Only consider trailing punctuation when followed by whitespace, closer, or end of line/text.
        let afterNextIsBoundary = (phraseEnd + 1 >= chars.count)
            || chars[phraseEnd + 1].isWhitespace
            || Self.isLineBreak(chars[phraseEnd + 1])
        guard afterNextIsBoundary else { return phraseEnd }

        let targetLayout: Layout = sourceLayout == .english ? .russian : .english
        if phraseStart > 0 && Self.isMatchingOuterWrapper(chars[phraseStart - 1], next) {
            return phraseEnd
        }

        let candidate = String(chars[phraseStart..<(phraseEnd + 1)])
        let mapped = mapper.map(text: candidate, from: sourceLayout, to: targetLayout)
        if let mappedLast = mapped.last, mappedLast != next, !mappedLast.isLetter {
            return phraseEnd + 1
        }
        return phraseEnd
    }

    // MARK: - Character Predicates

    private func isTokenMember(_ chars: [Character], at index: Int) -> Bool {
        let ch = chars[index]
        if isWordCharacter(ch) {
            return true
        }
        guard !Self.isLineBreak(ch), !ch.isWhitespace else {
            return false
        }
        // Never absorb '/' or '?' or '!'; never let ':' bridge '://'.
        if ch == "/" || ch == "?" || ch == "!" {
            return false
        }
        if ch == ":", index + 1 < chars.count, chars[index + 1] == "/" {
            return false
        }
        // Guard path/pipe separators ('\\', 'C:\', '||') while permitting Mac Russian '\'/'|' ('ё'/'Ё').
        if ch == "\\" {
            let isPathSeparator = (index > 0 && (chars[index - 1] == ":" || chars[index - 1] == "\\"))
                || (index + 1 < chars.count && chars[index + 1] == "\\")
            if isPathSeparator {
                return false
            }
        }
        if ch == "|" {
            let isLogicalOr = (index > 0 && chars[index - 1] == "|")
                || (index + 1 < chars.count && chars[index + 1] == "|")
            if isLogicalOr {
                return false
            }
        }
        if mapper.isTargetLetterKey(ch, from: .english, to: .russian) {
            return true
        }
        return false
    }

    private static func hasMatchingOuterCloserAfterPhraseEnd(
        opening: Character,
        in chars: [Character],
        from phraseEnd: Int
    ) -> Bool {
        var idx = phraseEnd
        while idx < chars.count {
            let ch = chars[idx]
            if isMatchingOuterWrapper(opening, ch) {
                return true
            }
            if ch == "." || ch == "," || ch == "!" || ch == "?" || ch == ";" || ch == ":" {
                idx += 1
                continue
            }
            return false
        }
        return false
    }

    private func isStandaloneLayoutParticle(in chars: [Character], at index: Int, sourceLayout: Layout) -> Bool {
        guard sourceLayout == .english else { return false }
        let ch = chars[index]
        guard ch == ";" || ch == "," else { return false }
        let prevIsSpace = index == 0 || chars[index - 1] == " " || chars[index - 1] == "\t"
        let nextIsSpace = index + 1 >= chars.count || chars[index + 1] == " " || chars[index + 1] == "\t"
        return prevIsSpace && nextIsSpace && mapper.isTargetLetterKey(ch, from: .english, to: .russian)
    }

    private func isAllowedPhraseSeparatorChar(_ ch: Character) -> Bool {
        if ch == " " || ch == "\t" {
            return true
        }
        switch ch {
        case ",", ".", "!", "?", ":", ";", "-", "–", "—", "\"", "'", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}", "(", ")":
            return true
        default:
            return false
        }
    }

    private func isNeutralBridgeToken(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isNumber || $0 == "-" || $0 == "–" || $0 == "—" }
    }

    private static func isMatchingOuterWrapper(_ a: Character, _ b: Character) -> Bool {
        (a == "\"" && b == "\"")
            || (a == "'" && b == "'")
            || (a == "\u{201C}" && b == "\u{201D}")
            || (a == "\u{2018}" && b == "\u{2019}")
            || (a == "[" && b == "]")
            || (a == "(" && b == ")")
            || (a == "{" && b == "}")
    }

    private static func isLineBreak(_ ch: Character) -> Bool {
        ch == "\n" || ch == "\r" || ch == "\u{2028}" || ch == "\u{2029}"
    }

    private func isWordCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else {
            return false
        }

        let value = scalar.value
        if scalar.isASCII {
            return (value >= 0x41 && value <= 0x5A)
                || (value >= 0x61 && value <= 0x7A)
                || (value >= 0x30 && value <= 0x39)
                || value == 0x005F
        }

        return CharacterSet.letters.contains(scalar)
            || CharacterSet.decimalDigits.contains(scalar)
    }
}

/// Pure-Domain fallback layout mapping used when `DefaultWordBoundaryDetector()`
/// is constructed without an infrastructure `LayoutMapping`.
private struct FallbackANSILayoutMapping: LayoutMapping {
    private static let enToRu: [Character: Character] = [
        "q": "й", "w": "ц", "e": "у", "r": "к", "t": "е", "y": "н", "u": "г", "i": "ш", "o": "щ", "p": "з",
        "[": "х", "]": "ъ",
        "a": "ф", "s": "ы", "d": "в", "f": "а", "g": "п", "h": "р", "j": "о", "k": "л", "l": "д",
        ";": "ж", "'": "э",
        "z": "я", "x": "ч", "c": "с", "v": "м", "b": "и", "n": "т", "m": "ь",
        ",": "б", ".": "ю", "`": "ё", "\\": "ё",
        "Q": "Й", "W": "Ц", "E": "У", "R": "К", "T": "Е", "Y": "Н", "U": "Г", "I": "Ш", "O": "Щ", "P": "З",
        "{": "Х", "}": "Ъ",
        "A": "Ф", "S": "Ы", "D": "В", "F": "А", "G": "П", "H": "Р", "J": "О", "K": "Л", "L": "Д",
        ":": "Ж", "\"": "Э",
        "Z": "Я", "X": "Ч", "C": "С", "V": "М", "B": "И", "N": "Т", "M": "Ь",
        "<": "Б", ">": "Ю", "~": "Ё", "|": "Ё",
        "/": ".", "?": ","
    ]

    private static let ruToEn: [Character: Character] = {
        var table: [Character: Character] = [:]
        for (en, ru) in enToRu {
            if ru.isLetter && table[ru] == nil {
                table[ru] = en
            }
        }
        table["."] = "/"
        table[","] = "?"
        return table
    }()

    func map(_ character: Character, from source: Layout, to target: Layout) -> Character? {
        if source == target {
            return character
        }
        switch (source, target) {
        case (.english, .russian):
            return Self.enToRu[character]
        case (.russian, .english):
            return Self.ruToEn[character]
        default:
            return nil
        }
    }

    func map(text: String, from source: Layout, to target: Layout) -> String {
        mapWithContext(text: text, from: source, to: target)
    }
}
