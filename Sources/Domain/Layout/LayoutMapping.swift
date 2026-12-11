/// Translates characters between keyboard layouts.
///
/// Implementations resolve the physical key that produces a character under
/// `source` and report the character the same key produces under `target`,
/// which is why the mapping is layout-driven rather than a transliteration.
public protocol LayoutMapping: Sendable {
    /// Returns the character produced under `target` by the key that produces
    /// `character` under `source`, or `nil` when no such mapping exists.
    func map(_ character: Character, from source: Layout, to target: Layout) -> Character?

    /// Translates `text` character by character, leaving characters without a
    /// mapping untouched.
    ///
    /// Implementations are expected to preserve the input character count so
    /// domain-level case preservation can be applied positionally.
    func map(text: String, from source: Layout, to target: Layout) -> String
}

public extension LayoutMapping {
    /// Returns `true` when `character` (or its typographic Smart Quote equivalent)
    /// under `source` maps to a letter under `target`.
    func isTargetLetterKey(_ character: Character, from source: Layout, to target: Layout) -> Bool {
        let normalized = Self.normalizedKeyForLayout(character, from: source, to: target)
        return map(normalized, from: source, to: target)?.isLetter == true
    }

    /// Context-aware string mapping between `source` and `target` layouts.
    ///
    /// Preserves balanced wrapping quotes, normalizes Smart Quotes attached to
    /// letters, disambiguates word-final `. , ;` Russian letters (`ю б ж`) from
    /// trailing prose punctuation, and preserves standard sentence punctuation.
    func mapWithContext(text: String, from source: Layout, to target: Layout) -> String {
        if source == target || text.isEmpty {
            return text
        }

        let chars = Array(text)
        let balancedQuoteIndices = Self.balancedOuterQuoteIndices(in: chars)
        let hasRussianWinQuestionKey = source == .english && target == .russian
            && map("&", from: .english, to: .russian) == "?"
            && chars.contains("&")

        var result = ""
        result.reserveCapacity(chars.count)

        for i in 0..<chars.count {
            let ch = chars[i]

            if ch.isNumber || ch == "_" || ch.isWhitespace {
                result.append(ch)
                continue
            }

            if balancedQuoteIndices.contains(i) {
                result.append(ch)
                continue
            }

            if source == .english && target == .russian {
                let normalized = Self.normalizedKeyForLayout(ch, from: .english, to: .russian)
                let prevChar: Character? = i > 0 ? chars[i - 1] : nil
                let nextChar: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                let prevIsSpaceOrStart = prevChar == nil || prevChar!.isWhitespace
                let nextIsSpaceOrEnd = nextChar == nil || nextChar!.isWhitespace
                let nextIsTrailingCloser = nextIsSpaceOrEnd || Self.isSentenceCloser(nextChar!)

                // Standalone `;` or `,` between spaces inside an EN->RU phrase (e.g. "z ; crfpfk" -> "я ж сказал").
                if prevIsSpaceOrStart && nextIsSpaceOrEnd && (normalized == ";" || normalized == ",") {
                    if let mapped = map(normalized, from: .english, to: .russian), mapped.isLetter,
                       Self.hasAdjacentASCIIWord(in: chars, around: i) {
                        result.append(mapped)
                        continue
                    }
                    result.append(ch)
                    continue
                }

                // Preserve literal '?' / '!' at sentence/clause boundary unless RussianWin '&' question key is used.
                if (ch == "?" || ch == "!") && nextIsTrailingCloser {
                    if ch == "?" && hasRussianWinQuestionKey, let mapped = map("?", from: .english, to: .russian) {
                        result.append(mapped)
                    } else {
                        result.append(ch)
                    }
                    continue
                }

                // Word-final ambiguous punctuation keys: '.', ',', ';', ':'.
                if (ch == "." || ch == "," || ch == ";" || ch == ":") && nextIsTrailingCloser {
                    if let mappedLetter = Self.resolveWordFinalRussianLetter(
                        key: ch,
                        mappedPrefix: result,
                        mapper: self
                    ) {
                        result.append(mappedLetter)
                    } else {
                        result.append(ch)
                    }
                    continue
                }

                // Smart Quotes adjacent to letters when '\'' or '"' maps to a Russian letter.
                if normalized != ch {
                    let prevIsWordChar = prevChar.map { $0.isLetter || isTargetLetterKey($0, from: .english, to: .russian) } ?? false
                    let nextIsWordChar = nextChar.map { $0.isLetter || isTargetLetterKey($0, from: .english, to: .russian) } ?? false
                    if (prevIsWordChar || nextIsWordChar), let mapped = map(normalized, from: .english, to: .russian), mapped.isLetter {
                        result.append(mapped)
                        continue
                    }
                }

                if let mapped = map(ch, from: .english, to: .russian) {
                    result.append(mapped)
                } else {
                    result.append(ch)
                }
                continue
            }

            if source == .russian && target == .english {
                let nextIsSpaceOrEnd = (i + 1 >= chars.count) || chars[i + 1].isWhitespace
                let isDelimiterPunctuation = (ch == "," || ch == "!" || ch == "?" || ch == ":" || ch == ";")
                if isDelimiterPunctuation && nextIsSpaceOrEnd {
                    result.append(ch)
                    continue
                }
            }

            if let mapped = map(ch, from: source, to: target) {
                result.append(mapped)
            } else {
                result.append(ch)
            }
        }

        return result
    }

    private static func normalizedKeyForLayout(_ character: Character, from source: Layout, to target: Layout) -> Character {
        guard source == .english && target == .russian else { return character }
        switch character {
        case "\u{2018}", "\u{2019}": // ‘ ’
            return "'"
        case "\u{201C}", "\u{201D}": // “ ”
            return "\""
        default:
            return character
        }
    }

    private static func balancedOuterQuoteIndices(in chars: [Character]) -> Set<Int> {
        var indices = Set<Int>()
        let quotePairs: [(open: Character, close: Character)] = [
            ("\"", "\""),
            ("'", "'"),
            ("\u{201C}", "\u{201D}"),
            ("\u{2018}", "\u{2019}")
        ]

        for (openChar, closeChar) in quotePairs {
            var stack: [Int] = []
            for i in 0..<chars.count {
                let ch = chars[i]
                let prevIsBoundary = i == 0 || chars[i - 1].isWhitespace || "([{\"'“‘".contains(chars[i - 1])
                let nextIsBoundary = i + 1 == chars.count || chars[i + 1].isWhitespace || ".,!?;:)]}\"'”’".contains(chars[i + 1])

                if openChar == closeChar {
                    if ch == openChar {
                        if let openIndex = stack.last, nextIsBoundary {
                            let inner = chars[(openIndex + 1)..<i]
                            if inner.contains(where: { $0.isLetter }) {
                                indices.insert(openIndex)
                                indices.insert(i)
                                stack.removeLast()
                                continue
                            }
                        }
                        if prevIsBoundary && i + 1 < chars.count && !chars[i + 1].isWhitespace {
                            stack.append(i)
                        }
                    }
                } else {
                    if ch == openChar && prevIsBoundary {
                        stack.append(i)
                    } else if ch == closeChar && nextIsBoundary, let openIndex = stack.last {
                        let inner = chars[(openIndex + 1)..<i]
                        if inner.contains(where: { $0.isLetter }) {
                            indices.insert(openIndex)
                            indices.insert(i)
                            stack.removeLast()
                        }
                    }
                }
            }
        }

        return indices
    }

    private static func isSentenceCloser(_ ch: Character) -> Bool {
        ".!?:;)]}\"'”’".contains(ch)
    }

    private static func hasAdjacentASCIIWord(in chars: [Character], around index: Int) -> Bool {
        var left = index - 1
        while left >= 0 && chars[left].isWhitespace { left -= 1 }
        var right = index + 1
        while right < chars.count && chars[right].isWhitespace { right += 1 }
        let leftIsLatin = left >= 0 && chars[left].isASCII && chars[left].isLetter
        let rightIsLatin = right < chars.count && chars[right].isASCII && chars[right].isLetter
        return leftIsLatin || rightIsLatin
    }

    private static func resolveWordFinalRussianLetter(
        key: Character,
        mappedPrefix: String,
        mapper: LayoutMapping
    ) -> Character? {
        guard let mapped = mapper.map(key, from: .english, to: .russian), mapped.isLetter else {
            return nil
        }

        // Extract the mapped Russian stem immediately before this punctuation key.
        var stemChars: [Character] = []
        for ch in mappedPrefix.reversed() {
            if ch.isLetter {
                stemChars.append(ch)
            } else {
                break
            }
        }
        guard !stemChars.isEmpty else { return nil }
        let stem = String(stemChars.reversed()).lowercased()
        guard let lastChar = stem.last else { return nil }

        let russianVowels: Set<Character> = ["а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я"]

        switch key {
        case ".":
            // Preserve trailing '.' on common Russian vowel-final sentence enders and past-tense -л verbs
            // (e.g. сказал., сделал., понял., был., хорошо., пока., спасибо., да.).
            if LayoutMappingConstants.commonRussianPeriodWords.contains(stem) {
                return nil
            }
            if lastChar == "л" {
                guard let penultimate = stem.dropLast().last, !russianVowels.contains(penultimate) else {
                    return nil
                }
                return mapped
            }
            if russianVowels.contains(lastChar) || lastChar == "ь" || lastChar == "ъ" {
                return mapped
            }
            return nil

        case ",":
            // Map ',' -> 'б' for known Russian -б word roots/suffixes while keeping prose commas intact.
            if LayoutMappingConstants.commonRussianCommaWords.contains(stem) {
                return nil
            }
            if LayoutMappingConstants.russianBeStems.contains(stem)
                || LayoutMappingConstants.russianBeSuffixes.contains(where: { stem.hasSuffix($0) }) {
                return mapped
            }
            return nil

        case ";":
            // Map ';' -> 'ж' for known Russian -ж word roots/suffixes while keeping prose semicolons intact.
            if LayoutMappingConstants.commonRussianSemicolonWords.contains(stem) {
                return nil
            }
            if LayoutMappingConstants.russianZheStems.contains(stem)
                || LayoutMappingConstants.russianZheSuffixes.contains(where: { stem.hasSuffix($0) }) {
                return mapped
            }
            return nil

        default:
            return nil
        }
    }
}

private enum LayoutMappingConstants {
    static let commonRussianCommaWords: Set<String> = [
        "да", "но", "не", "ну", "на", "то", "что", "кто", "это", "все", "всё",
        "уже", "еще", "ещё", "где", "куда", "когда", "тогда", "пока", "хотя",
        "если", "или", "спасибо", "хорошо", "надо", "можно", "дела", "дома",
        "слово", "тебе", "себе", "мне", "меня", "тебя", "него", "нее", "неё",
        "потом", "потому", "очень", "сегодня", "завтра", "вчера"
    ]

    static let commonRussianPeriodWords: Set<String> = commonRussianCommaWords
        .subtracting(["дела"])
        .union([
            "было", "ладно", "отлично", "нормально", "понятно", "конечно",
            "наверное", "возможно", "правда", "круто", "классно", "ясно",
            "точно", "нужно", "пожалуйста", "тоже", "сюда", "туда"
        ])

    static let russianBeStems: Set<String> = [
        "хле", "гри", "зу", "ду", "клу", "ло", "бо", "гро", "сно", "жло",
        "чу", "сру", "ку", "ра", "кра", "шта", "па", "ром", "ям", "ним",
        "тром", "гер", "гор", "сер", "стол", "что", "ли", "зо", "ту", "тру",
        "шу", "гу", "ры", "лы", "глы", "жа", "сла", "гра"
    ]

    static let russianBeSuffixes: [String] = [
        "сугро", "гардеро", "микро", "аэро", "ледору", "прору", "масшта",
        "прора", "ширпотре", "погре", "ястре", "изги", "уши", "сги", "поги",
        "ущер", "пригу", "заги", "переги", "хле", "гри", "клу", "шта"
    ]

    static let commonRussianSemicolonWords: Set<String> = [
        "уже", "то", "но", "да", "не", "где", "еще", "ещё", "пока", "хорошо"
    ]

    static let russianZheStems: Set<String> = [
        "му", "но", "у", "ё", "е", "чи", "мор", "пля", "эта", "гара",
        "бага", "мане", "мира", "тира", "витра", "кура", "фура", "воя",
        "пасса", "колла", "монта", "шанта", "ажиота", "экипа", "корте",
        "ста", "рубе", "мяте", "грабе", "черте", "дро", "сто", "стра",
        "стри", "пы", "кор", "дер", "бли", "ни", "све", "ры"
    ]

    static let russianZheSuffixes: [String] = [
        "гара", "бага", "эта", "пля", "мане", "мира", "тира", "витра",
        "кура", "фура", "пасса", "колла", "монта", "шанта", "ажиота",
        "экипа", "корте", "рубе", "мяте", "грабе", "черте", "стра",
        "стри", "поддер", "задер", "выдер", "прода", "пробе", "плате"
    ]
}
