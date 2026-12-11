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

        let resolved: Character?
        switch key {
        case ".":
            // Map '.' -> 'ю' only when the stem forms a known 1st-person singular -ю verb
            // (e.g. люблю, знаю, считаю); otherwise the '.' is ordinary prose punctuation.
            resolved = LayoutMappingConstants.russianFirstPersonYuForms.contains(stem + String(mapped)) ? mapped : nil

        case ",":
            // Map ',' -> 'б' only for the curated Russian -б word stems; commas after ordinary words stay prose.
            resolved = LayoutMappingConstants.russianBeStems.contains(stem) ? mapped : nil

        case ";":
            // Map ';' -> 'ж' only for the curated Russian -ж word stems; semicolons after ordinary words stay prose.
            resolved = LayoutMappingConstants.russianZheStems.contains(stem) ? mapped : nil

        default:
            resolved = nil
        }

        guard let resolved else { return nil }
        // Keep Caps Lock: a letter supplied by a punctuation key follows the stem's case.
        return stemChars.allSatisfy(\.isUppercase) ? Character(resolved.uppercased()) : resolved
    }
}

private enum LayoutMappingConstants {
    /// Complete 1st-person singular present/future forms ending in `ю`; every entry must end in `ю`.
    /// Used to tell `люблю` (typed `k.,k.`) from a sentence-final period after a noun.
    /// Deliberately omits forms that are also common standalone words (`даю`, `мою`, `целую`).
    static let russianFirstPersonYuForms: Set<String> = [
        "люблю", "знаю", "делаю", "пью", "думаю", "читаю", "говорю", "стою", "сплю",
        "пою", "таю", "сею", "вею", "грею", "брею", "шью", "лью", "вью", "бью",
        "жую", "кую", "дую", "рисую", "работаю", "отвечаю", "спрашиваю", "помогаю",
        "понимаю", "помню", "ловлю", "куплю", "смотрю", "считаю", "узнаю", "встаю",
        "устаю", "меняю", "решаю", "открываю", "закрываю", "покупаю", "проверяю",
        "показываю", "рассказываю", "умею", "танцую", "начинаю", "заканчиваю",
        "продолжаю", "забываю", "вспоминаю", "объясняю", "отправляю", "возвращаю",
        "сохраняю", "обновляю", "запускаю", "удаляю", "добавляю", "включаю", "выключаю"
    ]

    /// Stems of words whose final `б` key is typed as `,` (e.g. `[kt,` -> хлеб).
    /// Every entry must be a prefix that cannot stand alone as a word, otherwise prose commas break.
    static let russianBeStems: Set<String> = [
        "хле", "гри", "зу", "ду", "клу", "бо", "гро", "сно", "жло", "ку",
        "кра", "шта", "тром", "гер", "гор", "сер", "зо", "шу", "гу", "ры",
        "глы", "жа", "сла", "гра"
    ]

    /// Stems of words whose final `ж` key is typed as `;` (e.g. `ve;` -> муж).
    /// Every entry must be a prefix that cannot stand alone as a word, otherwise prose semicolons break.
    static let russianZheStems: Set<String> = [
        "му", "чи", "пля", "гара", "бага", "мане", "тира", "витра", "пасса",
        "колла", "монта", "шанта", "ажиота", "экипа", "корте", "рубе", "мяте",
        "грабе", "черте", "стра", "стри", "пы", "све", "ры"
    ]
}
