import Foundation

protocol FixTextUseCaseProtocol {
    @discardableResult
    func execute(excludingApplicationBundleIdentifiers: [String]) -> FixOutcome
    func clearUndoState()
}

extension FixTextUseCaseProtocol {
    @discardableResult
    func execute() -> FixOutcome {
        execute(excludingApplicationBundleIdentifiers: [])
    }

    func clearUndoState() {}
}

final class LiveFixTextUseCase: FixTextUseCaseProtocol {
    private struct LastFixRecord {
        let target: TextTarget
        let replacedRange: SelectionRangeSnapshot
        let originalText: String
        let replacedText: String
        let previousInputSourceID: String?
    }

    private let runtime: AppRuntime
    private let transformer: TextTransforming
    private let wordBoundaryDetector: WordBoundaryDetecting
    private var lastFixRecord: LastFixRecord?

    init(
        runtime: AppRuntime,
        transformer: TextTransforming,
        wordBoundaryDetector: WordBoundaryDetecting? = nil
    ) {
        self.runtime = runtime
        self.transformer = transformer
        self.wordBoundaryDetector = wordBoundaryDetector ?? DefaultWordBoundaryDetector(mapper: runtime.layoutMapper)
    }

    func clearUndoState() {
        lastFixRecord = nil
    }

    @discardableResult
    func execute(excludingApplicationBundleIdentifiers: [String]) -> FixOutcome {
        let pendingUndo = lastFixRecord
        lastFixRecord = nil

        guard let application = runtime.activeApplication else {
            return .failed(.noActiveApplication)
        }
        guard !ExceptionMatcher.contains(application, in: excludingApplicationBundleIdentifiers) else {
            return .excluded
        }

        let resolvedContext: TextContext
        switch runtime.inspectTextContext(in: application) {
        case let .available(context):
            resolvedContext = context
        case let .unavailable(reason):
            return outcome(from: reason)
        }

        let context = resolvedContext.selection

        if let record = pendingUndo,
           record.target.matches(resolvedContext.target),
           canUndo(record, in: context) {
            switch runtime.replaceText(
                resolvedContext.target,
                range: record.replacedRange,
                context: context,
                expectedText: record.replacedText,
                with: record.originalText
            ) {
            case let .success(_, viaClipboard):
                if let previousInputSourceID = record.previousInputSourceID {
                    runtime.selectInputSource(id: previousInputSourceID)
                }
                return .fixed(viaClipboard: viaClipboard)
            case let .unavailable(reason):
                return outcome(from: reason)
            }
        }

        let targetRange: SelectionRangeSnapshot
        let targetText: String
        if context.isCaretContext {
            guard let caretOffset = characterOffset(forUTF16Offset: context.range.location, in: context.text),
                  let boundary = wordBoundaryDetector.detect(in: context.text, caretOffset: caretOffset),
                  let range = utf16Range(forCharacterRange: boundary.range, in: context.text) else {
                return .nothingToFix
            }
            targetRange = range
            targetText = boundary.text
        } else {
            targetRange = context.range
            targetText = context.text
        }

        let transformation: TransformationResult
        let targetLayout: Layout?
        if let simpleTransformer = transformer as? SimpleTextTransformer {
            let outcomeWithLayout = simpleTransformer.transformWithLayout(targetText)
            transformation = outcomeWithLayout.result
            targetLayout = outcomeWithLayout.targetLayout
        } else {
            transformation = transformer.transform(targetText)
            if case let .transformed(replacement) = transformation {
                targetLayout = MajorityLayoutDetector().detect(replacement).layout
            } else {
                targetLayout = nil
            }
        }

        guard case let .transformed(replacement) = transformation else {
            return .nothingToFix
        }

        let previousInputSourceID = runtime.currentInputSourceID

        switch runtime.replaceText(
            resolvedContext.target,
            range: targetRange,
            context: context,
            expectedText: targetText,
            with: replacement
        ) {
        case let .success(actualReplacedRange, viaClipboard):
            lastFixRecord = LastFixRecord(
                target: resolvedContext.target,
                replacedRange: actualReplacedRange,
                originalText: targetText,
                replacedText: replacement,
                previousInputSourceID: previousInputSourceID
            )
            if let targetLayout {
                runtime.selectInputSource(for: targetLayout)
            }
            return .fixed(viaClipboard: viaClipboard)
        case let .unavailable(reason):
            return outcome(from: reason)
        }
    }

    private func canUndo(_ record: LastFixRecord, in context: SelectionSnapshot) -> Bool {
        if context.isCaretContext {
            return AccessibilityTextService.substring(in: record.replacedRange, of: context.text) == record.replacedText
                && context.range.location >= record.replacedRange.location
                && context.range.location <= record.replacedRange.location + record.replacedRange.length
        }
        return context.range == record.replacedRange
            && context.text == record.replacedText
    }

    private func outcome(from failure: SelectionProbeFailure) -> FixOutcome {
        switch failure {
        case .missingPermission:
            return .failed(.missingPermission)
        case .noFocusedElement:
            return .failed(.noFocusedElement)
        case .secureField:
            return .secureField
        case .noSelection:
            return .nothingToFix
        case .unsupported:
            return .unsupported
        case let .accessibilityError(error):
            return .failed(.accessibilityError(error.rawValue))
        }
    }

    private func outcome(from failure: SelectionWriteFailure) -> FixOutcome {
        switch failure {
        case let .probe(probeFailure):
            return outcome(from: probeFailure)
        case .pasteUnverified:
            return .pasteUnverified
        case .clipboardRestoreFailed:
            return .failed(.clipboardRestoreFailed)
        case .clipboardSuperseded:
            return .failed(.clipboardSuperseded)
        }
    }

    /// Converts a UTF-16 offset (as reported by the Accessibility API) into a character
    /// offset, or `nil` when the offset does not land on a character boundary.
    private func characterOffset(forUTF16Offset offset: Int, in text: String) -> Int? {
        guard offset >= 0, offset <= text.utf16.count else { return nil }
        let utf16Index = String.Index(utf16Offset: offset, in: text)
        guard let characterIndex = utf16Index.samePosition(in: text) else { return nil }
        return text.distance(from: text.startIndex, to: characterIndex)
    }

    /// Converts a character range into a UTF-16 `SelectionRangeSnapshot` without
    /// materializing the text as an array.
    private func utf16Range(forCharacterRange range: Range<Int>, in text: String) -> SelectionRangeSnapshot? {
        guard range.lowerBound >= 0,
              let start = text.index(text.startIndex, offsetBy: range.lowerBound, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: range.count, limitedBy: text.endIndex) else {
            return nil
        }
        let location = start.utf16Offset(in: text)
        let length = end.utf16Offset(in: text) - location
        guard location >= 0, length >= 0 else { return nil }
        return SelectionRangeSnapshot(location: location, length: length)
    }
}
