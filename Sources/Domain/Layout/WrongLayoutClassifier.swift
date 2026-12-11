import Foundation

/// Pure-domain classifier that distinguishes mistyped wrong-layout tokens from
/// valid words in the active typing layout using phonotactics, bigram scores,
/// and compact high-frequency word sets.
public struct WrongLayoutClassifier: Sendable {
    public init() {}

    public func isWrongLayoutToken(
        _ token: String,
        sourceLayout: Layout,
        mapper: LayoutMapping,
        allowAllCaps: Bool = false
    ) -> Bool {
        let targetLayout: Layout = sourceLayout == .english ? .russian : .english
        guard let core = extractCore(from: token, sourceLayout: sourceLayout, targetLayout: targetLayout, mapper: mapper) else {
            return false
        }

        if containsDisqualifier(core, sourceLayout: sourceLayout, targetLayout: targetLayout, mapper: mapper, allowAllCaps: allowAllCaps) {
            return false
        }

        let chars = Array(core)
        if chars.count == 1 {
            return isDisjointSingleLetter(chars[0], sourceLayout: sourceLayout, targetLayout: targetLayout, mapper: mapper)
        }

        let mapped = mapper.map(text: core, from: sourceLayout, to: targetLayout)
        let originalLower = core.lowercased()
        let mappedLower = mapped.lowercased()

        if sourceLayout == .english {
            // Unambiguous non-letter keys inside/leading a token that map to Cyrillic letters (e.g. 'kkbyf, ;bpym, cj,frf, [kt,, k.,k.).
            let hasTargetLetterPunctuation = chars.contains { ch in
                !ch.isLetter && mapper.isTargetLetterKey(ch, from: .english, to: .russian)
            }
            if hasTargetLetterPunctuation && containsRussianVowel(mappedLower) {
                return true
            }

            if originalLower == "tot" {
                return true
            }

            if Self.commonRussianWords.contains(mappedLower) && !Self.commonEnglishWords.contains(originalLower) {
                return true
            }
            if Self.commonEnglishWords.contains(originalLower) {
                return false
            }

            let enScore = scoreEnglish(originalLower)
            let ruScore = scoreRussian(mappedLower)
            return ruScore > enScore
        } else {
            if Self.commonEnglishWords.contains(mappedLower) && !Self.commonRussianWords.contains(originalLower) {
                return true
            }
            if Self.commonRussianWords.contains(originalLower) {
                return false
            }

            let ruScore = scoreRussian(originalLower)
            let enScore = scoreEnglish(mappedLower)
            return enScore > ruScore
        }
    }

    // MARK: - Core Extraction & Disqualifiers

    private func extractCore(
        from token: String,
        sourceLayout: Layout,
        targetLayout: Layout,
        mapper: LayoutMapping
    ) -> String? {
        var chars = Array(token)
        guard !chars.isEmpty else { return nil }

        // Strip balanced outer quotes if present (e.g. "hello" or “hello”).
        if chars.count >= 2, let first = chars.first, let last = chars.last,
           Self.isMatchingQuotePair(first, last) {
            chars.removeFirst()
            chars.removeLast()
        }

        // Strip leading characters that are neither letters nor target-layout letter keys.
        while let first = chars.first,
              !first.isLetter,
              !first.isNumber,
              !mapper.isTargetLetterKey(first, from: sourceLayout, to: targetLayout) {
            chars.removeFirst()
        }

        // Strip trailing punctuation that stays punctuation rather than mapping to a word-final letter.
        while chars.count > 1, let last = chars.last, !last.isLetter, !last.isNumber {
            if sourceLayout == .english,
               mapper.isTargetLetterKey(last, from: .english, to: .russian) {
                let candidate = String(chars)
                let mapped = mapper.map(text: candidate, from: .english, to: .russian)
                if mapped.last?.isLetter == true {
                    break
                }
            }
            chars.removeLast()
        }
        if chars.count == 1, let only = chars.first,
           !only.isLetter, !only.isNumber,
           !mapper.isTargetLetterKey(only, from: sourceLayout, to: targetLayout) {
            chars.removeLast()
        }

        guard !chars.isEmpty else { return nil }
        return String(chars)
    }

    private func containsDisqualifier(
        _ core: String,
        sourceLayout: Layout,
        targetLayout: Layout,
        mapper: LayoutMapping,
        allowAllCaps: Bool
    ) -> Bool {
        if core.contains("_") || core.contains("@") || core.contains("://") {
            return true
        }

        let chars = Array(core)
        var hasLetter = false
        var hasDigit = false
        var letterCount = 0
        var uppercaseAsciiLetterCount = 0

        for i in 0..<chars.count {
            let ch = chars[i]
            if ch.isNumber {
                hasDigit = true
            } else if ch.isLetter {
                hasLetter = true
                letterCount += 1
                if ch.isASCII && ch.isUppercase {
                    uppercaseAsciiLetterCount += 1
                }
                if i > 0 {
                    let prev = chars[i - 1]
                    if prev.isASCII && prev.isLowercase && ch.isASCII && ch.isUppercase {
                        return true // camelCase identifier (e.g. SwiftUI)
                    }
                }
            } else if ch == "/" || ch == "\\" {
                if !mapper.isTargetLetterKey(ch, from: sourceLayout, to: targetLayout) {
                    return true
                }
            }
        }

        if hasDigit && hasLetter {
            return true // arm64, v2
        }
        if hasDigit && !hasLetter {
            return true
        }

        if sourceLayout == .english && !allowAllCaps && letterCount >= 2 && uppercaseAsciiLetterCount == letterCount {
            return true // ALL_CAPS acronym like PR, API
        }

        return false
    }

    private func isDisjointSingleLetter(
        _ ch: Character,
        sourceLayout: Layout,
        targetLayout: Layout,
        mapper: LayoutMapping
    ) -> Bool {
        let lower = Character(String(ch).lowercased())
        let mappedChar = mapper.map(lower, from: sourceLayout, to: targetLayout)
            ?? mapper.map(ch, from: sourceLayout, to: targetLayout)
        guard let mapped = mappedChar else { return false }
        let mappedLower = String(mapped).lowercased()

        if sourceLayout == .english {
            return Self.russianSingleLetters.contains(mappedLower)
        } else {
            return Self.englishSingleLetters.contains(mappedLower)
        }
    }

    // MARK: - Phonotactic & Bigram Scoring

    private func scoreEnglish(_ word: String) -> Int {
        let chars = Array(word)
        guard !chars.isEmpty else { return -100 }
        var score = 0

        let enVowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var hasVowel = false
        var consonantRun = 0
        var maxConsonantRun = 0

        for ch in chars {
            guard ch.isASCII && ch.isLetter else {
                score -= 18
                consonantRun = 0
                continue
            }
            if enVowels.contains(ch) {
                hasVowel = true
                consonantRun = 0
            } else {
                consonantRun += 1
                if consonantRun > maxConsonantRun {
                    maxConsonantRun = consonantRun
                }
            }
        }

        if chars.count >= 2 && !hasVowel {
            score -= 32
        }
        if maxConsonantRun >= 4 {
            score -= 18 * (maxConsonantRun - 3)
        }

        for i in 0..<(chars.count - 1) {
            let bigram = String([chars[i], chars[i + 1]])
            if Self.topEnglishBigrams.contains(bigram) {
                score += 6
            } else if Self.impossibleEnglishBigrams.contains(bigram) {
                score -= 14
            }
        }

        return score
    }

    private func scoreRussian(_ word: String) -> Int {
        let chars = Array(word)
        guard !chars.isEmpty else { return -100 }
        var score = 0

        let ruVowels: Set<Character> = ["а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я"]
        var hasVowel = false
        var consonantRun = 0
        var maxConsonantRun = 0

        if let first = chars.first, first == "ь" || first == "ъ" || first == "ы" {
            score -= 30
        }

        for i in 0..<chars.count {
            let ch = chars[i]
            guard Self.isCyrillicLowercase(ch) else {
                score -= 22
                consonantRun = 0
                continue
            }

            if (ch == "ь" || ch == "ъ"), i > 0, ruVowels.contains(chars[i - 1]) {
                score -= 20
            }

            if ruVowels.contains(ch) {
                hasVowel = true
                consonantRun = 0
            } else if ch != "ь" && ch != "ъ" {
                consonantRun += 1
                if consonantRun > maxConsonantRun {
                    maxConsonantRun = consonantRun
                }
            }
        }

        if chars.count >= 2 && !hasVowel {
            score -= 32
        }
        if maxConsonantRun >= 5 {
            score -= 16 * (maxConsonantRun - 4)
        }

        for i in 0..<(chars.count - 1) {
            let bigram = String([chars[i], chars[i + 1]])
            if Self.topRussianBigrams.contains(bigram) {
                score += 6
            } else if Self.impossibleRussianBigrams.contains(bigram) {
                score -= 14
            }
        }

        return score
    }

    private func containsRussianVowel(_ text: String) -> Bool {
        let ruVowels: Set<Character> = ["а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я"]
        return text.contains(where: { ruVowels.contains($0) })
    }

    private static func isCyrillicLowercase(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x0430...0x044F).contains(v) || v == 0x0451
    }

    private static func isMatchingQuotePair(_ a: Character, _ b: Character) -> Bool {
        (a == "\"" && b == "\"")
            || (a == "'" && b == "'")
            || (a == "\u{201C}" && b == "\u{201D}")
            || (a == "\u{2018}" && b == "\u{2019}")
    }

    // MARK: - Compact Static Language Tables

    private static let russianSingleLetters: Set<String> = [
        "я", "в", "и", "с", "к", "у", "о", "а", "ж", "б"
    ]

    private static let englishSingleLetters: Set<String> = [
        "a", "i"
    ]

    private static let commonEnglishWords: Set<String> = [
        "the", "be", "to", "of", "and", "in", "that", "have", "it", "for",
        "not", "on", "with", "he", "as", "you", "do", "at", "this", "but",
        "his", "by", "from", "they", "we", "say", "her", "she", "or", "an",
        "will", "my", "one", "all", "would", "there", "their", "what", "so", "up",
        "out", "if", "about", "who", "get", "which", "go", "me", "when", "make",
        "can", "like", "time", "no", "just", "him", "know", "take", "people", "into",
        "year", "your", "good", "some", "could", "them", "see", "other", "than", "then",
        "now", "look", "only", "come", "its", "over", "think", "also", "back", "after",
        "use", "two", "how", "our", "work", "first", "well", "way", "even", "new",
        "want", "because", "any", "these", "give", "day", "most", "us", "is", "are",
        "was", "were", "been", "being", "has", "had", "does", "did", "done", "should",
        "must", "might", "need", "try", "let", "put", "keep", "run", "set", "call",
        "check", "hello", "world", "apple", "slack", "github", "git", "fix", "text", "code",
        "test", "tests", "app", "mac", "macos", "file", "files", "build", "merge", "commit",
        "branch", "push", "pull", "issue", "open", "close", "read", "write", "edit", "save",
        "find", "search", "start", "stop", "send", "wait", "true", "false", "null", "none",
        "type", "name", "user", "data", "list", "item", "line", "word", "words", "help",
        "here", "where", "why", "yes", "please", "thanks", "thank", "sorry", "sure", "okay",
        "great", "nice", "fine", "done", "ready", "next", "last", "more", "less", "many",
        "much", "very", "still", "already", "never", "always", "maybe", "really", "actually", "today",
        "tomorrow", "yesterday", "week", "month", "home", "page", "link", "note", "notes", "plan",
        "spec", "task", "review", "change", "changes", "update", "error", "warning", "debug", "release",
        "main", "local", "remote", "server", "client", "view", "model", "state", "value", "key",
        "keys", "layout", "hotkey", "window", "menu", "icon", "font", "color", "light", "dark"
    ]

    private static let commonRussianWords: Set<String> = [
        "и", "в", "не", "на", "я", "быть", "он", "что", "это", "с",
        "как", "а", "то", "все", "всё", "она", "так", "его", "но", "да",
        "ты", "к", "у", "же", "вы", "за", "бы", "по", "только", "ее",
        "её", "мне", "было", "вот", "от", "меня", "еще", "ещё", "нет", "о",
        "из", "ему", "теперь", "когда", "даже", "ну", "вдруг", "ли", "если", "уже",
        "или", "ни", "был", "него", "до", "вас", "нибудь", "опять", "уж", "вам",
        "ведь", "там", "потом", "себя", "ничего", "ей", "может", "они", "тут", "где",
        "есть", "надо", "ней", "для", "мы", "тебя", "их", "чем", "была", "сам",
        "чтоб", "без", "будто", "чего", "раз", "тоже", "себе", "под", "будет", "тогда",
        "кто", "этот", "того", "потому", "этого", "какой", "совсем", "ним", "здесь", "этом",
        "один", "почти", "мой", "тем", "чтобы", "нее", "неё", "сейчас", "были", "куда",
        "зачем", "всех", "можно", "при", "наконец", "два", "об", "другой", "хоть", "после",
        "над", "больше", "тот", "через", "эти", "нас", "про", "всего", "них", "какая",
        "много", "разве", "три", "эту", "моя", "свою", "этой", "перед", "иногда", "лучше",
        "чуть", "том", "нельзя", "такой", "им", "более", "всегда", "конечно", "всю", "между",
        "привет", "пока", "дела", "хорошо", "спасибо", "пожалуйста", "давай", "ладно", "нормально", "отлично",
        "собака", "кошка", "хлеб", "вода", "дом", "окно", "утро", "вечер", "день", "ночь",
        "время", "год", "человек", "люди", "жизнь", "работа", "город", "страна", "слово", "книга",
        "рука", "глаз", "место", "вопрос", "ответ", "письмо", "строка", "текст", "код", "файл",
        "раскладка", "клавиатура", "наука", "эллина", "люблю", "знаю", "думаю", "хочу", "могу", "буду",
        "надо", "нужно", "очень", "просто", "сегодня", "завтра", "вчера", "скоро", "рядом", "почему",
        "откуда", "сколько", "каждый", "новый", "старый", "первый", "второй", "другой", "свой", "наш",
        "ваш", "мир", "муж", "жена", "друг", "мама", "папа", "сын", "дочь", "брат",
        "сестра", "чай", "кофе", "стол", "стул", "дверь", "путь", "дело", "мысль", "идея",
        "пароль", "ошибка", "проверка", "проект", "задача", "версия", "система", "память", "программа", "компьютер"
    ]

    private static let topEnglishBigrams: Set<String> = [
        "th", "he", "in", "er", "an", "re", "on", "at", "en", "nd",
        "ti", "es", "or", "te", "of", "ed", "is", "it", "al", "ar",
        "st", "to", "nt", "ng", "se", "ha", "as", "ou", "io", "le",
        "ve", "co", "me", "de", "hi", "ri", "ro", "ic", "ne", "ea",
        "ra", "ce", "li", "ch", "ll", "be", "ma", "si", "om", "ur",
        "ca", "el", "ta", "la", "ns", "di", "fo", "ho", "pe", "ec",
        "pr", "no", "ct", "us", "ac", "ot", "il", "tr", "ly", "nc",
        "et", "ut", "ss", "so", "rs", "un", "lo", "wa", "ge", "ie",
        "wh", "ee", "wi", "em", "ad", "ol", "rt", "po", "we", "na",
        "ul", "ni", "ts", "ow", "pa", "ke", "mi", "ti", "ai", "sh",
        "os", "pl", "im", "bl", "ic", "ex", "ck", "ch", "oo", "ak",
        "id", "ig", "op", "ug", "up", "ab", "iv", "ev", "ov", "ay",
        "ry", "ty", "gh", "fi", "ix", "gi", "wo", "rl", "ld", "pp",
        "sl", "ac", "ub", "qu", "fr", "gr", "cr", "br", "dr", "sp",
        "sw", "tw", "cl", "fl", "gl", "sk", "sm", "sn", "wr", "kn",
        "ph", "sc", "tr", "wh", "ng", "nk", "mp", "mb", "rd", "rm",
        "rn", "rp", "rk", "rl", "lt", "ld", "lf", "lk", "lm", "lp",
        "ft", "pt", "xt", "sk", "sp", "ct", "nt", "nd", "st", "ss"
    ]

    private static let impossibleEnglishBigrams: Set<String> = [
        "qx", "qz", "jq", "jx", "jz", "qj", "qk", "qy", "vq", "vx",
        "wx", "zx", "xj", "xk", "xq", "xz", "zj", "zk", "zq", "bx",
        "cx", "dx", "fx", "gx", "hx", "kx", "lx", "mx", "nx", "px",
        "rx", "sx", "tx", "bf", "bk", "bm", "bn", "bp", "bv", "bw",
        "bz", "cf", "cg", "cj", "cm", "cn", "cp", "cv", "cw", "cz",
        "df", "dk", "dm", "dn", "dp", "dq", "dt", "dx", "dz", "fb",
        "fc", "fd", "fg", "fh", "fj", "fk", "fm", "fn", "fp", "fq",
        "fv", "fw", "fz", "gb", "gc", "gd", "gf", "gj", "gk", "gp",
        "gq", "gv", "gw", "gz", "hb", "hc", "hd", "hf", "hg", "hh",
        "hj", "hk", "hl", "hm", "hn", "hp", "hq", "hr", "hs", "hv",
        "hz", "jb", "jc", "jd", "jf", "jg", "jh", "jj", "jk", "jl",
        "jm", "jn", "jp", "jr", "js", "jt", "jv", "jw", "kb", "kc",
        "kd", "kf", "kg", "kj", "kk", "km", "kp", "kq", "kr", "kv",
        "kz", "lk", "lj", "lq", "lr", "lw", "lz", "mf", "mg", "mh",
        "mj", "mk", "mq", "mr", "mv", "mw", "mz", "nb", "nf", "nh",
        "nj", "np", "nq", "nr", "nv", "nw", "nz", "pb", "pc", "pd",
        "pf", "pg", "pj", "pk", "pm", "pn", "pq", "pv", "pw", "pz",
        "tb", "tc", "td", "tf", "tg", "tj", "tk", "tl", "tm", "tn",
        "tp", "tq", "tv", "tz", "vb", "vc", "vd", "vf", "vg", "vh",
        "vj", "vk", "vl", "vm", "vn", "vp", "vr", "vs", "vt", "vv",
        "vw", "vz", "wb", "wc", "wf", "wg", "wj", "wk", "wm", "wp",
        "wq", "wv", "ww", "wz", "zb", "zc", "zd", "zf", "zg", "zh",
        "zm", "zn", "zp", "zr", "zs", "zt", "zv", "zw"
    ]

    private static let topRussianBigrams: Set<String> = [
        "ст", "но", "то", "на", "ен", "ов", "ни", "ра", "во", "ко",
        "ро", "го", "ал", "пр", "ли", "по", "ор", "ре", "ос", "от",
        "та", "те", "ка", "не", "ер", "ел", "ол", "ет", "ва", "ла",
        "ло", "ти", "ан", "ом", "ес", "ак", "ри", "ин", "об", "ве",
        "де", "ие", "ны", "ть", "ск", "ль", "ил", "ам", "да", "за",
        "ви", "ис", "ле", "он", "од", "со", "ед", "ит", "ки", "до",
        "ем", "ии", "мо", "ме", "ив", "тр", "ок", "ас", "ми", "же",
        "им", "ав", "яв", "ар", "ся", "вс", "бы", "че", "ди", "пе",
        "ма", "ик", "ат", "па", "их", "си", "бо", "ей", "ру", "аз",
        "чт", "ых", "сп", "ия", "ег", "ая", "бл", "уж", "ой", "ьн",
        "ут", "гл", "зд", "сл", "еч", "кр", "му", "ну", "ту", "лу",
        "бу", "ку", "жу", "су", "чу", "шу", "ду", "гу", "пу", "ру",
        "ча", "жа", "ша", "ща", "чи", "жи", "ши", "щи", "чн", "шн",
        "зн", "сн", "вн", "мн", "дн", "тн", "лн", "рн", "кл", "пл",
        "тв", "св", "дв", "зв", "гв", "хв", "кв", "бр", "вр", "гр",
        "др", "зр", "мр", "нр", "ср", "фр", "хр", "ск", "ст", "сп",
        "св", "см", "сн", "сл", "сх", "вт", "вс", "вп", "вк", "вз",
        "вл", "вр", "вм", "вн", "гд", "кт", "мг", "нт", "рт", "лт",
        "мп", "нд", "рд", "лд", "нг", "рг", "рк", "лк", "нк", "чк",
        "шк", "жк", "зк", "дк", "тк", "бк", "вк", "гк", "пк", "фк",
        "юб", "лю", "бл", "ющ", "аю", "яю", "ею", "ую", "ою", "ию",
        "ье", "ьи", "ью", "ья", "ьё", "ъе", "ъя", "ъю", "ъё", "эл",
        "эк", "эт", "ау", "ук", "ут", "ул", "уч", "чш", "ек", "иб",
        "ей", "ай", "ой", "ый", "ий", "уй", "эй", "яй", "юй", "ёй"
    ]

    private static let impossibleRussianBigrams: Set<String> = [
        "жя", "жю", "шя", "шю", "чя", "чю", "щя", "щю", "жы", "шы",
        "ця", "цю", "йй", "ьь", "ъъ", "ъа", "ъи", "ъо", "ъу", "ъы",
        "ъэ", "ьа", "ьу", "ьы", "ьэ", "ыь", "ыъ", "ыы", "ёь", "ёъ",
        "аь", "еь", "иь", "оь", "уь", "эь", "юь", "яь", "аъ", "еъ",
        "иъ", "оъ", "уъ", "эъ", "юъ", "яъ", "фщ", "щф", "шщ", "щш",
        "жщ", "щж", "цщ", "щц", "чщ", "щч", "хщ", "щх", "гщ", "щг",
        "дщ", "щд", "бщ", "щб", "пщ", "щп", "кщ", "щк", "тщ", "щт"
    ]
}
