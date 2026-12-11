import Testing
@testable import Henge

struct WordBoundaryDetectorTests {
    @Test
    func detectsWholeWordWhenCaretIsAtEnd() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "ghbdtn", caretOffset: 6)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 0..<6)
    }

    @Test
    func detectsWholeWordWhenCaretIsAtStart() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "ghbdtn", caretOffset: 0)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 0..<6)
    }

    @Test
    func detectsWordWhenCaretIsInsideToken() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "ghbdtn", caretOffset: 3)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 0..<6)
    }

    @Test
    func detectsPreviousWordWhenCaretFollowsWhitespace() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "hello ghbdtn", caretOffset: 11)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 6..<12)
    }

    @Test
    func detectsPreviousWordWhenCaretFollowsDelimitedPunctuation() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "ghbdtn, ", caretOffset: 8)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 0..<6)
    }

    @Test
    func detectsWordWrappedInPunctuation() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "(ghbdtn)!", caretOffset: 9)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 1..<7)
    }

    @Test
    func ignoresPunctuationAndWhitespaceOnlyInputs() {
        let detector = DefaultWordBoundaryDetector()

        #expect(detector.detect(in: "!!!", caretOffset: 1) == nil)
        #expect(detector.detect(in: " ", caretOffset: 1) == nil)
        #expect(detector.detect(in: "", caretOffset: 0) == nil)
    }

    @Test
    func keepsDigitsAndUnderscoreInsideToken() {
        let detector = DefaultWordBoundaryDetector()

        let boundary = detector.detect(in: "ghbdtn_123", caretOffset: 10)

        #expect(boundary?.text == "ghbdtn_123")
        #expect(boundary?.range == 0..<10)
    }

    @Test
    func handlesEmojiPrefixWithCharacterOffsets() {
        let detector = DefaultWordBoundaryDetector()

        let clamped = detector.detect(in: "🎉ghbdtn", caretOffset: 8)
        #expect(clamped?.text == "ghbdtn")
        #expect(clamped?.range == 1..<7)

        let atEnd = detector.detect(in: "🎉ghbdtn", caretOffset: 7)
        #expect(atEnd?.text == "ghbdtn")
        #expect(atEnd?.range == 1..<7)
    }

    @Test
    func handlesCombiningMarksWithCharacterOffsets() {
        let detector = DefaultWordBoundaryDetector()
        let text = "cafe\u{0301} ghbdtn"

        let boundary = detector.detect(in: text, caretOffset: text.count)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 5..<11)
    }

    @Test
    func doesNotTruncateTokensLongerThanWindow() {
        let detector = DefaultWordBoundaryDetector()

        let token300 = String(repeating: "a", count: 300)
        let boundary300 = detector.detect(in: token300, caretOffset: 150)
        #expect(boundary300?.text == token300)
        #expect(boundary300?.range == 0..<300)

        let token4096 = String(repeating: "a", count: 4096)
        let boundary4096 = detector.detect(in: token4096, caretOffset: 2048)
        #expect(boundary4096?.text == token4096)
        #expect(boundary4096?.range == 0..<4096)

        let padded = "   " + token300 + "   "
        let fromTrailingSpace = detector.detect(in: padded, caretOffset: padded.count)
        #expect(fromTrailingSpace?.text == token300)
        #expect(fromTrailingSpace?.range == 3..<303)

        let fromLeadingSpace = detector.detect(in: padded, caretOffset: 0)
        #expect(fromLeadingSpace?.text == token300)
        #expect(fromLeadingSpace?.range == 3..<303)
    }

    @Test
    func findsNearestTokenWhenCaretIsAtWindowEdgeInWhitespace() {
        let detector = DefaultWordBoundaryDetector()

        // "far" ends 257 characters before caret (outside the 256-char backward window),
        // while "near" is 1 space after caret inside the forward window.
        let textPastBackwardWindow = "far" + String(repeating: " ", count: 257) + "near"
        let forwardBoundary = detector.detect(in: textPastBackwardWindow, caretOffset: 3 + 256)
        #expect(forwardBoundary?.text == "near")
        #expect(forwardBoundary?.range == 260..<264)

        // "edge" ends 255 spaces before caret (its last character is at distance 256, inside the window).
        let textInsideBackwardWindow = "edge" + String(repeating: " ", count: 255) + " near"
        let backwardBoundary = detector.detect(in: textInsideBackwardWindow, caretOffset: 4 + 255)
        #expect(backwardBoundary?.text == "edge")
        #expect(backwardBoundary?.range == 0..<4)

        // Forward window: 255 spaces places "near" at offset 255 (inside the 256-char window),
        // while 256 spaces places "far" at offset 256 (outside the window).
        let textInsideForwardWindow = String(repeating: " ", count: 255) + "near"
        let nearForward = detector.detect(in: textInsideForwardWindow, caretOffset: 0)
        #expect(nearForward?.text == "near")
        #expect(nearForward?.range == 255..<259)

        let textOutsideForwardWindow = String(repeating: " ", count: 256) + "far"
        #expect(detector.detect(in: textOutsideForwardWindow, caretOffset: 0) == nil)
    }

    @Test
    func detectsSingleWordInLargeDocumentAroundCaret() {
        let detector = DefaultWordBoundaryDetector()
        let padding = String(repeating: " ", count: 50_000)
        let text = padding + "ghbdtn" + padding

        let boundary = detector.detect(in: text, caretOffset: 50_003)

        #expect(boundary?.text == "ghbdtn")
        #expect(boundary?.range == 50_000..<50_006)
    }

    @Test
    func detectsFollowingWordFromZeroAndReturnsNilForPunctuationOnly() {
        let detector = DefaultWordBoundaryDetector()

        let following = detector.detect(in: "   ghbdtn", caretOffset: 0)
        #expect(following?.text == "ghbdtn")
        #expect(following?.range == 3..<9)

        #expect(detector.detect(in: "...,,,!!!", caretOffset: 4) == nil)
    }

    @Test
    func prefersPreviousWordOnDelimiterBetweenWordsAndClampsNegativeOffset() {
        let detector = DefaultWordBoundaryDetector()

        let between = detector.detect(in: "hello world", caretOffset: 5)
        #expect(between?.text == "hello")
        #expect(between?.range == 0..<5)

        let clampedNegative = detector.detect(in: "hello", caretOffset: -5)
        #expect(clampedNegative?.text == "hello")
        #expect(clampedNegative?.range == 0..<5)
    }

    @Test
    func includesLayoutLetterPunctuationAndSmartQuotesInSingleWords() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        let detector = DefaultWordBoundaryDetector(mapper: mapper)

        #expect(detector.detect(in: "'kkbyf", caretOffset: 6) == WordBoundary(text: "'kkbyf", range: 0..<6))
        #expect(detector.detect(in: "‘kkbyf", caretOffset: 6) == WordBoundary(text: "‘kkbyf", range: 0..<6))
        #expect(detector.detect(in: "“kkbyf", caretOffset: 6) == WordBoundary(text: "“kkbyf", range: 0..<6))
        #expect(detector.detect(in: "cj,frf", caretOffset: 6) == WordBoundary(text: "cj,frf", range: 0..<6))
        #expect(detector.detect(in: "[kt,", caretOffset: 4) == WordBoundary(text: "[kt,", range: 0..<4))
        #expect(detector.detect(in: "k.,k.", caretOffset: 5) == WordBoundary(text: "k.,k.", range: 0..<5))
        #expect(detector.detect(in: "\"ghbdtn\"", caretOffset: 8) == WordBoundary(text: "ghbdtn", range: 1..<7))
    }

    @Test
    func expandsAcrossMultiWordWrongLayoutPhraseAndStopsAtValidWordsOrNewlines() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        let detector = DefaultWordBoundaryDetector(mapper: mapper)

        // Full phrase with trailing '?' left untouched when '?' maps to '?':
        let phrase = "ghbdtn rfr ltkf?"
        #expect(detector.detect(in: phrase, caretOffset: phrase.count) == WordBoundary(text: "ghbdtn rfr ltkf", range: 0..<15))

        // Stops after valid English words and acronyms:
        let mixed = "Check PR, ghbdtn rfr ltkf?"
        #expect(detector.detect(in: mixed, caretOffset: mixed.count) == WordBoundary(text: "ghbdtn rfr ltkf", range: 10..<25))

        // Includes capitalized 1-letter Russian sentence starters, prepositions, particles, and Caps Lock phrases:
        let sentenceStarter = "Z nen, f ns ult?"
        #expect(detector.detect(in: sentenceStarter, caretOffset: sentenceStarter.count) == WordBoundary(text: "Z nen, f ns ult", range: 0..<15))

        let particle = "z ; crfpfk"
        #expect(detector.detect(in: particle, caretOffset: particle.count) == WordBoundary(text: "z ; crfpfk", range: 0..<10))

        let capsPhrase = "GHBDTN RFR LTKF?"
        #expect(detector.detect(in: capsPhrase, caretOffset: capsPhrase.count) == WordBoundary(text: "GHBDTN RFR LTKF", range: 0..<15))

        // Caret in the middle of a wrong-layout phrase expands both backward and forward on the same line:
        #expect(detector.detect(in: phrase, caretOffset: 8) == WordBoundary(text: "ghbdtn rfr ltkf", range: 0..<15))

        // Never crosses newline boundaries:
        let multiline = "ghbdtn\nrfr ltkf"
        #expect(detector.detect(in: multiline, caretOffset: multiline.count) == WordBoundary(text: "rfr ltkf", range: 7..<15))
    }

    @Test
    func preservesWordFinalLayoutLetterKeysAndMacRussianBackslashPipe() throws {
        let bundledMapper = NativeKeyboardLayoutMapper.bundled()
        let bundledDetector = DefaultWordBoundaryDetector(mapper: bundledMapper)

        #expect(bundledDetector.detect(in: "cvt[", caretOffset: 4) == WordBoundary(text: "cvt[", range: 0..<4))
        #expect(bundledDetector.detect(in: "fkj'", caretOffset: 4) == WordBoundary(text: "fkj'", range: 0..<4))
        #expect(bundledDetector.detect(in: "to`", caretOffset: 3) == WordBoundary(text: "to`", range: 0..<3))

        let abc = try #require(
            NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.ABC")
                ?? NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.US")
        )
        let ruMac = try #require(NativeKeyboardLayoutMapper.loadInstalledLayoutData(sourceID: "com.apple.keylayout.Russian"))
        let macMapper = NativeKeyboardLayoutMapper(layoutData: [.english: abc, .russian: ruMac], keyboardType: 40)
        let macDetector = DefaultWordBoundaryDetector(mapper: macMapper)

        #expect(macDetector.detect(in: "\\krf", caretOffset: 4) == WordBoundary(text: "\\krf", range: 0..<4))
        #expect(macDetector.detect(in: "|krf", caretOffset: 4) == WordBoundary(text: "|krf", range: 0..<4))
        #expect(macDetector.detect(in: "to\\", caretOffset: 3) == WordBoundary(text: "to\\", range: 0..<3))
        #expect(macDetector.detect(in: "C:\\Users", caretOffset: 8) == WordBoundary(text: "Users", range: 3..<8))
    }

    @Test
    func preservesBalancedOuterQuotesAcrossQuotedWordsWithPunctuationAndQuotedPhrases() {
        let mapper = NativeKeyboardLayoutMapper.bundled()
        let detector = DefaultWordBoundaryDetector(mapper: mapper)

        #expect(detector.detect(in: "\"ghbdtn\",", caretOffset: 9) == WordBoundary(text: "ghbdtn", range: 1..<7))
        #expect(detector.detect(in: "“ghbdtn”,", caretOffset: 9) == WordBoundary(text: "ghbdtn", range: 1..<7))
        #expect(detector.detect(in: "'ghbdtn',", caretOffset: 9) == WordBoundary(text: "ghbdtn", range: 1..<7))

        let quotedPhrase = "\"ghbdtn rfr ltkf\""
        #expect(detector.detect(in: quotedPhrase, caretOffset: quotedPhrase.count) == WordBoundary(text: "ghbdtn rfr ltkf", range: 1..<16))
        #expect(detector.detect(in: "“ghbdtn rfr ltkf”", caretOffset: 17) == WordBoundary(text: "ghbdtn rfr ltkf", range: 1..<16))
        #expect(detector.detect(in: "'ghbdtn rfr ltkf'", caretOffset: 17) == WordBoundary(text: "ghbdtn rfr ltkf", range: 1..<16))
        #expect(detector.detect(in: "\"ghbdtn rfr ltkf?\"", caretOffset: 18) == WordBoundary(text: "ghbdtn rfr ltkf", range: 1..<16))

        let unbalanced = "'kkbyf rfr ltkf"
        #expect(detector.detect(in: unbalanced, caretOffset: unbalanced.count) == WordBoundary(text: "'kkbyf rfr ltkf", range: 0..<15))
    }
}
