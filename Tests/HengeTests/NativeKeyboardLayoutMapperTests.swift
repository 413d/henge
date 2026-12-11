import Testing
@testable import Henge

struct NativeKeyboardLayoutMapperTests {
    @Test
    func mapsBasicEnglishToRussianAlphabet() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map("q", from: .english, to: .russian) == "й")
        #expect(mapper.map("w", from: .english, to: .russian) == "ц")
        #expect(mapper.map("e", from: .english, to: .russian) == "у")
        #expect(mapper.map("r", from: .english, to: .russian) == "к")
    }

    @Test
    func mapsBasicRussianToEnglishAlphabet() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map("й", from: .russian, to: .english) == "q")
        #expect(mapper.map("ц", from: .russian, to: .english) == "w")
        #expect(mapper.map("у", from: .russian, to: .english) == "e")
    }

    @Test
    func mapsUppercasePreservingCase() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map("Q", from: .english, to: .russian) == "Й")
        #expect(mapper.map("W", from: .english, to: .russian) == "Ц")
        #expect(mapper.map("Й", from: .russian, to: .english) == "Q")
    }

    @Test
    func mapsPunctuationAndBrackets() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map("[", from: .english, to: .russian) == "х")
        #expect(mapper.map("]", from: .english, to: .russian) == "ъ")
        #expect(mapper.map(";", from: .english, to: .russian) == "ж")
        #expect(mapper.map("'", from: .english, to: .russian) == "э")
        #expect(mapper.map(",", from: .english, to: .russian) == "б")
        #expect(mapper.map(".", from: .english, to: .russian) == "ю")
    }

    @Test
    func mapsFullStrings() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map(text: "ghbdtn", from: .english, to: .russian) == "привет")
        #expect(mapper.map(text: "ghbdtn, vbh!", from: .english, to: .russian) == "привет, мир!")
        #expect(mapper.map(text: "ghbdtn_123", from: .english, to: .russian) == "привет_123")
        #expect(mapper.map(text: "привет", from: .russian, to: .english) == "ghbdtn")
    }

    @Test
    func preservesUnmappedCharacters() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map("1", from: .english, to: .russian) == "1")
        #expect(mapper.map(" ", from: .english, to: .russian) == " ")
        #expect(mapper.map("🎉", from: .english, to: .russian) == nil)
    }

    @Test
    func fallsBackToBundledAnsiTableWhenSystemLayoutDataIsUnavailable() {
        let mapper = NativeKeyboardLayoutMapper(layoutData: [:])
        #expect(mapper.map("q", from: .english, to: .russian) == "й")
        #expect(mapper.map("Q", from: .english, to: .russian) == "Й")
        #expect(mapper.map("[", from: .english, to: .russian) == "х")
        #expect(mapper.map("й", from: .russian, to: .english) == "q")
        #expect(mapper.map(text: "ghbdtn, vbh!", from: .english, to: .russian) == "привет, мир!")
    }

    @Test
    func defaultInitializerWorksSafelyOffMainThread() async {
        let mapped = await Task.detached {
            NativeKeyboardLayoutMapper().map(text: "ghbdtn", from: .english, to: .russian)
        }.value

        #expect(mapped == "привет")
    }

    @Test
    func mapsLeadingAndInWordLayoutPunctuationAndSmartQuotes() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map(text: "'kkbyf", from: .english, to: .russian) == "эллина")
        #expect(mapper.map(text: "\"kkbyf", from: .english, to: .russian) == "Эллина")
        #expect(mapper.map(text: "‘kkbyf", from: .english, to: .russian) == "эллина")
        #expect(mapper.map(text: "“kkbyf", from: .english, to: .russian) == "Эллина")
        #expect(mapper.map(text: ";bpym", from: .english, to: .russian) == "жизнь")
        #expect(mapper.map(text: "cj,frf", from: .english, to: .russian) == "собака")
        #expect(mapper.map(text: "k.,jdm", from: .english, to: .russian) == "любовь")
    }

    @Test
    func preservesBalancedOuterQuotesWhileMappingInnerWords() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map(text: "\"ghbdtn\"", from: .english, to: .russian) == "\"привет\"")
        #expect(mapper.map(text: "'ghbdtn'", from: .english, to: .russian) == "'привет'")
        #expect(mapper.map(text: "“ghbdtn”", from: .english, to: .russian) == "“привет”")
    }

    @Test
    func disambiguatesWordFinalRussianLettersFromTrailingPunctuation() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map(text: "[kt,", from: .english, to: .russian) == "хлеб")
        #expect(mapper.map(text: "k.,k.", from: .english, to: .russian) == "люблю")
        #expect(mapper.map(text: "pyf.", from: .english, to: .russian) == "знаю")
        #expect(mapper.map(text: "ve;", from: .english, to: .russian) == "муж")
        #expect(mapper.map(text: "cvt[", from: .english, to: .russian) == "смех")
        #expect(mapper.map(text: "z ; crfpfk", from: .english, to: .russian) == "я ж сказал")
        #expect(mapper.map(text: "ghbdtn, vbh!", from: .english, to: .russian) == "привет, мир!")
        #expect(mapper.map(text: "lf, rfr ltkf?", from: .english, to: .russian) == "да, как дела?")
        #expect(mapper.map(text: "ghbdtn.", from: .english, to: .russian) == "привет.")
    }

    @Test
    func synthesizesRussianMacAndRussianWinAcrossAnsiAndIsoAndNormalizesLatinDiaeresisYo() throws {
        let abc = try #require(
            NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.ABC")
                ?? NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.US")
        )
        let ruMac = try #require(NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.Russian"))
        let ruWin = try #require(NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.RussianWin"))

        let macMapper = NativeKeyboardLayoutMapper(layoutData: [.english: abc, .russian: ruMac], keyboardType: 40)
        #expect(macMapper.map(text: "\\krf", from: .english, to: .russian) == "ёлка")
        #expect(macMapper.map(text: "|krf", from: .english, to: .russian) == "Ёлка")
        #expect(macMapper.map("`", from: .english, to: .russian) == "]")

        let winAnsiMapper = NativeKeyboardLayoutMapper(layoutData: [.english: abc, .russian: ruWin], keyboardType: 40)
        #expect(winAnsiMapper.map(text: "`krf", from: .english, to: .russian) == "ёлка")
        #expect(winAnsiMapper.map("~", from: .english, to: .russian) == "\u{0401}")
        #expect(winAnsiMapper.map("\u{00CB}", from: .russian, to: .english) == "~")
        #expect(winAnsiMapper.map(text: "ghbdtn? rfr ltkf&", from: .english, to: .russian) == "привет, как дела?")
        #expect(winAnsiMapper.map(text: "ghbdtn rfr ltkf?", from: .english, to: .russian) == "привет как дела?")

        let winIsoMapper = NativeKeyboardLayoutMapper(layoutData: [.english: abc, .russian: ruWin], keyboardType: 41)
        #expect(winIsoMapper.map(text: "§krf", from: .english, to: .russian) == "ёлка")
        #expect(winIsoMapper.map("±", from: .english, to: .russian) == "\u{0401}")
    }

    @Test
    func preservesTrailingPeriodOnCommonRussianSentenceEndersAndPastTenseVerbs() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        #expect(mapper.map(text: "crfpfk.", from: .english, to: .russian) == "сказал.")
        #expect(mapper.map(text: "cltkfk.", from: .english, to: .russian) == "сделал.")
        #expect(mapper.map(text: "gjyzk.", from: .english, to: .russian) == "понял.")
        #expect(mapper.map(text: ",sk.", from: .english, to: .russian) == "был.")
        #expect(mapper.map(text: "[jhjij.", from: .english, to: .russian) == "хорошо.")
        #expect(mapper.map(text: "gjrf.", from: .english, to: .russian) == "пока.")
        #expect(mapper.map(text: "cgfcb,j.", from: .english, to: .russian) == "спасибо.")
        #expect(mapper.map(text: "lf.", from: .english, to: .russian) == "да.")

        // Genuine -ю verbs still disambiguate trailing '.' -> 'ю':
        #expect(mapper.map(text: "k.,k.", from: .english, to: .russian) == "люблю")
        #expect(mapper.map(text: "pyf.", from: .english, to: .russian) == "знаю")
        #expect(mapper.map(text: "ltkf.", from: .english, to: .russian) == "делаю")
        #expect(mapper.map(text: "gm.", from: .english, to: .russian) == "пью")
    }

    @Test
    func preservesProsePunctuationOnNonVerbFinalWords() {
        let mapper = NativeKeyboardLayoutMapper.bundled()

        // Sentence-final '.' after nouns/adverbs must survive:
        #expect(mapper.map(text: "d rbyj.", from: .english, to: .russian) == "в кино.")
        #expect(mapper.map(text: "nj rfrjt ltkj.", from: .english, to: .russian) == "то какое дело.")
        #expect(mapper.map(text: "vfvf.", from: .english, to: .russian) == "мама.")

        // Commas/semicolons after ordinary words must survive:
        #expect(mapper.map(text: "Eib, ujhkj, yjc", from: .english, to: .russian) == "Уши, горло, нос")
        #expect(mapper.map(text: "cnjk,", from: .english, to: .russian) == "стол,")
        #expect(mapper.map(text: "kb,", from: .english, to: .russian) == "ли,")
        #expect(mapper.map(text: "cnj;", from: .english, to: .russian) == "сто;")

        // Prose punctuation after standalone words must survive:
        #expect(mapper.map(text: "c ybv, b", from: .english, to: .russian) == "с ним, и")
        #expect(mapper.map(text: "z k.,k. hjv,", from: .english, to: .russian) == "я люблю ром,")
        #expect(mapper.map(text: "ytn vbhf,", from: .english, to: .russian) == "нет мира,")
        #expect(mapper.map(text: "e vtyz tcnm vjh,", from: .english, to: .russian) == "у меня есть мор,")
        #expect(mapper.map(text: "ytn vbhf;", from: .english, to: .russian) == "нет мира;")
        #expect(mapper.map(text: "e vtyz tcnm vjh;", from: .english, to: .russian) == "у меня есть мор;")

        // Caps Lock keeps the case of a letter supplied by a punctuation key:
        #expect(mapper.map(text: "VE;", from: .english, to: .russian) == "МУЖ")

        // Productive 1st-person -ю verbs still convert:
        #expect(mapper.map(text: "cxbnf.", from: .english, to: .russian) == "считаю")
        #expect(mapper.map(text: "dctulf yfxbyf.", from: .english, to: .russian) == "всегда начинаю")

        // Genuine -б / -ж word endings still convert:
        #expect(mapper.map(text: "[kt,", from: .english, to: .russian) == "хлеб")
        #expect(mapper.map(text: "ve;", from: .english, to: .russian) == "муж")
        #expect(mapper.map(text: "cvt[", from: .english, to: .russian) == "смех")
    }
}
