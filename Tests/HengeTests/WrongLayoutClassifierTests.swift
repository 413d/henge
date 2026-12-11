import Testing
@testable import Henge

struct WrongLayoutClassifierTests {
    private let classifier = WrongLayoutClassifier()
    private let mapper = NativeKeyboardLayoutMapper.bundled()

    @Test
    func recognizesMistypedRussianWordsTypedInEnglishLayout() {
        for token in [
            "ghbdtn", "rfr", "ltkf", "'kkbyf", "“kkbyf", ";bpym", "cj,frf",
            "[kt,", "k.,k.", "enhj", "jryj", "yferf", "hfcrkflrf", "ekexibv",
            "nen", "xnj", "tot"
        ] {
            #expect(classifier.isWrongLayoutToken(token, sourceLayout: .english, mapper: mapper), "Expected mistyped RU: \(token)")
        }
    }

    @Test
    func rejectsValidEnglishWordsCodeIdentifiersAndAcronyms() {
        for token in [
            "Check", "hello", "world", "Slack", "github", "fix", "text", "the",
            "and", "for", "with", "from", "SwiftUI", "fix_text", "arm64", "v2",
            "https://apple.com", "user@mac.com"
        ] {
            #expect(!classifier.isWrongLayoutToken(token, sourceLayout: .english, mapper: mapper), "Expected valid EN: \(token)")
        }
        #expect(!classifier.isWrongLayoutToken("PR", sourceLayout: .english, mapper: mapper, allowAllCaps: false))
        #expect(!classifier.isWrongLayoutToken("API", sourceLayout: .english, mapper: mapper, allowAllCaps: false))
    }

    @Test
    func handlesSingleLetterDisjointWordsAndCapsLockMode() {
        for token in ["z", "Z", "d", "D", "b", "c", "r", "e", "j", "f", "F", ";"] {
            #expect(classifier.isWrongLayoutToken(token, sourceLayout: .english, mapper: mapper), "Expected mistyped 1-char RU: \(token)")
        }
        for token in ["a", "A", "I", "i"] {
            #expect(!classifier.isWrongLayoutToken(token, sourceLayout: .english, mapper: mapper), "Expected valid 1-char EN: \(token)")
        }
        #expect(classifier.isWrongLayoutToken("GHBDTN", sourceLayout: .english, mapper: mapper, allowAllCaps: true))
        #expect(classifier.isWrongLayoutToken("RFR", sourceLayout: .english, mapper: mapper, allowAllCaps: true))
    }

    @Test
    func recognizesMistypedEnglishWordsTypedInRussianLayoutAndRejectsValidRussian() {
        for token in ["руддщ", "цщкдв", "фззду", "срусл", "пше", "ашч", "ш", "ф"] {
            #expect(classifier.isWrongLayoutToken(token, sourceLayout: .russian, mapper: mapper), "Expected mistyped EN: \(token)")
        }
        for token in ["привет", "как", "дела", "эллина", "собака", "хлеб", "люблю", "я", "в", "и", "не", "на", "что"] {
            #expect(!classifier.isWrongLayoutToken(token, sourceLayout: .russian, mapper: mapper), "Expected valid RU: \(token)")
        }
    }
}
