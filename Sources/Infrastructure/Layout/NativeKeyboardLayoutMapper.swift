import Foundation
import Carbon

/// Maps characters and text between keyboard layouts by inspecting macOS
/// system keyboard layout data via Carbon TIS and `UCKeyTranslate`.
///
/// When system layout data is not accessible (such as headless test environments
/// or restricted security contexts), a bundled ANSI fallback table is used.
public final class NativeKeyboardLayoutMapper: LayoutMapping, @unchecked Sendable {
    private typealias Tables = (enToRu: [Character: Character], ruToEn: [Character: Character])

    private let customTables: Tables?

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedSystemTables: Tables?
    nonisolated(unsafe) private static var observersRegistered = false

    /// Creates a mapper backed by the bundled ANSI fallback tables without
    /// querying Carbon TIS or `UCKeyTranslate`.
    public static func bundled() -> NativeKeyboardLayoutMapper {
        NativeKeyboardLayoutMapper(layoutData: [:])
    }

    /// Invalidates the cached system layout tables so the next lookup re-reads
    /// the user's enabled macOS input sources.
    public static func invalidateSystemCache() {
        lock.lock()
        cachedSystemTables = nil
        lock.unlock()
    }

    /// Creates a mapper with dynamically resolved system layouts, or with injected
    /// layout data and optional hardware keyboard type for testing.
    ///
    /// - Parameters:
    ///   - layoutData: An optional dictionary mapping `Layout` to raw `Data`
    ///     representing `UCKeyboardLayout`. Pass an empty dictionary `[:]` to trigger
    ///     the bundled ANSI fallback.
    ///   - keyboardType: Optional `UCKeyTranslate` keyboard type override (`40`/`43` ANSI, `41` ISO).
    public init(layoutData: [Layout: Data]? = nil, keyboardType: UInt32? = nil) {
        if let customData = layoutData {
            if let usData = customData[.english],
               let ruData = customData[.russian],
               let built = Self.buildTables(usData: usData, ruData: ruData, keyboardType: keyboardType) {
                self.customTables = built
            } else {
                self.customTables = Self.fallbackTables()
            }
            return
        }

        self.customTables = nil
        _ = Self.getOrBuildSystemTables(keyboardType: keyboardType)
    }

    private func activeTables() -> Tables {
        if let customTables {
            return customTables
        }
        return Self.getOrBuildSystemTables(keyboardType: nil)
    }

    private static func getOrBuildSystemTables(keyboardType: UInt32?) -> Tables {
        lock.lock()
        if let cached = cachedSystemTables, keyboardType == nil {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolveOnMain: () -> Tables = {
            registerObserversIfNeeded()

            let resolvedKeyboardType = keyboardType ?? UInt32(LMGetKbdType())
            if let (usData, ruData) = resolveSystemLayoutPair(),
               let built = buildTables(usData: usData, ruData: ruData, keyboardType: resolvedKeyboardType) {
                return built
            }
            return fallbackTables()
        }

        let builtTables: Tables
        if Thread.isMainThread {
            builtTables = resolveOnMain()
        } else {
            builtTables = DispatchQueue.main.sync(execute: resolveOnMain)
        }

        if keyboardType == nil {
            lock.lock()
            cachedSystemTables = builtTables
            lock.unlock()
        }
        return builtTables
    }

    private static func registerObserversIfNeeded() {
        lock.lock()
        let alreadyRegistered = observersRegistered
        if !alreadyRegistered {
            observersRegistered = true
        }
        lock.unlock()

        guard !alreadyRegistered else { return }

        let center = DistributedNotificationCenter.default()
        let enabledChanged = Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        let selectedChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

        center.addObserver(forName: enabledChanged, object: nil, queue: nil) { _ in
            invalidateSystemCache()
        }
        center.addObserver(forName: selectedChanged, object: nil, queue: nil) { _ in
            invalidateSystemCache()
        }
    }

    // MARK: - LayoutMapping

    public func map(_ character: Character, from source: Layout, to target: Layout) -> Character? {
        if source == target {
            return character
        }
        if character.isNumber || character.isWhitespace {
            return character
        }
        let tables = activeTables()
        switch (source, target) {
        case (.english, .russian):
            return tables.enToRu[character]
        case (.russian, .english):
            return tables.ruToEn[character]
        default:
            return nil
        }
    }

    public func map(text: String, from source: Layout, to target: Layout) -> String {
        mapWithContext(text: text, from: source, to: target)
    }

    // MARK: - System Layout Loading

    internal static func loadInstalledLayoutData(sourceID: String) -> Data? {
        let lookup: () -> Data? = {
            let properties = [kTISPropertyInputSourceType: kTISTypeKeyboardLayout] as CFDictionary
            guard let list = TISCreateInputSourceList(properties, true)?.takeRetainedValue() as? [TISInputSource] else {
                return nil
            }
            for source in list {
                guard let idPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { continue }
                let id = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
                if id == sourceID, let data = layoutData(from: source) {
                    return data
                }
            }
            return nil
        }

        if Thread.isMainThread {
            return lookup()
        }
        return DispatchQueue.main.sync(execute: lookup)
    }

    private static func resolveSystemLayoutPair() -> (usData: Data, ruData: Data)? {
        let currentSource = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
        let currentLanguages = currentSource.map(languages(of:)) ?? []

        let enabledProps = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsEnabled: kCFBooleanTrue as Any
        ] as CFDictionary
        let enabledSources = (TISCreateInputSourceList(enabledProps, false)?.takeRetainedValue() as? [TISInputSource]) ?? []

        let enData = resolveLayoutData(
            languagePrefix: "en",
            currentSource: currentLanguages.contains(where: { $0.hasPrefix("en") }) ? currentSource : nil,
            enabledSources: enabledSources,
            fallbackSourceIDs: ["com.apple.keylayout.ABC", "com.apple.keylayout.US"]
        )

        let ruData = resolveLayoutData(
            languagePrefix: "ru",
            currentSource: currentLanguages.contains(where: { $0.hasPrefix("ru") }) ? currentSource : nil,
            enabledSources: enabledSources,
            fallbackSourceIDs: ["com.apple.keylayout.Russian", "com.apple.keylayout.RussianWin"]
        )

        guard let enData, let ruData else {
            return nil
        }
        return (enData, ruData)
    }

    private static func resolveLayoutData(
        languagePrefix: String,
        currentSource: TISInputSource?,
        enabledSources: [TISInputSource],
        fallbackSourceIDs: [String]
    ) -> Data? {
        if let currentSource, let data = layoutData(from: currentSource) {
            return data
        }

        for source in enabledSources where languages(of: source).contains(where: { $0.hasPrefix(languagePrefix) }) {
            if let data = layoutData(from: source) {
                return data
            }
        }

        if let langSource = TISCopyInputSourceForLanguage(languagePrefix as CFString)?.takeRetainedValue(),
           let data = layoutData(from: langSource) {
            return data
        }

        for sourceID in fallbackSourceIDs {
            if let data = loadInstalledLayoutData(sourceID: sourceID) {
                return data
            }
        }

        return nil
    }

    private static func languages(of source: TISInputSource) -> [String] {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else {
            return []
        }
        let cfArray = Unmanaged<CFArray>.fromOpaque(ptr).takeUnretainedValue()
        return (cfArray as? [String]) ?? []
    }

    private static func layoutData(from source: TISInputSource) -> Data? {
        guard let dataPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let cfData = Unmanaged<CFData>.fromOpaque(dataPtr).takeUnretainedValue()
        return cfData as Data
    }

    // MARK: - Dynamic Table Synthesis via UCKeyTranslate

    private static func buildTables(
        usData: Data,
        ruData: Data,
        keyboardType: UInt32? = nil
    ) -> Tables? {
        var enToRu: [Character: Character] = [:]
        var ruToEn: [Character: Character] = [:]
        let resolvedKeyboardType = keyboardType ?? UInt32(LMGetKbdType())

        // Standard ANSI/ISO typing keycodes 0...52
        for keyCode: UInt16 in 0...52 {
            // Skip non-typing control keys: return (36), tab (48), space (49), delete (51)
            if keyCode == 36 || keyCode == 48 || keyCode == 49 || keyCode == 51 {
                continue
            }
            for modifier in [UInt32(0), UInt32(shiftKey >> 8)] {
                if let enChar = translateKey(data: usData, keyCode: keyCode, modifierState: modifier, keyboardType: resolvedKeyboardType),
                   var ruChar = translateKey(data: ruData, keyCode: keyCode, modifierState: modifier, keyboardType: resolvedKeyboardType) {
                    // RussianWin Shift+tilde on ANSI produces U+00CB (Latin Ë); normalize to Cyrillic U+0401 (Ё).
                    if ruChar == "\u{00CB}" {
                        ruChar = "\u{0401}"
                    }
                    enToRu[enChar] = ruChar
                    ruToEn[ruChar] = enChar
                    if ruChar == "\u{0401}" {
                        ruToEn["\u{00CB}"] = enChar
                    }
                }
            }
        }

        // Only backfill missing letters so layout-specific punctuation keys (e.g. '`' -> ']' on Mac Russian) are preserved.
        let fallback = fallbackTables()
        for (k, v) in fallback.enToRu where k.isLetter && enToRu[k] == nil {
            enToRu[k] = v
        }
        for (k, v) in fallback.ruToEn where k.isLetter && ruToEn[k] == nil {
            ruToEn[k] = v
        }

        guard !enToRu.isEmpty else { return nil }
        return (enToRu, ruToEn)
    }

    private static func translateKey(
        data: Data,
        keyCode: UInt16,
        modifierState: UInt32,
        keyboardType: UInt32
    ) -> Character? {
        let cfData = data as CFData
        guard let layoutHeader = CFDataGetBytePtr(cfData) else { return nil }
        let keyboardLayoutPtr = UnsafeRawPointer(layoutHeader).bindMemory(to: UCKeyboardLayout.self, capacity: 1)
        var deadKeyState: UInt32 = 0
        let maxStringLength = 4
        var actualStringLength = 0
        var unicodeString = [UniChar](repeating: 0, count: maxStringLength)

        let result = UCKeyTranslate(
            keyboardLayoutPtr,
            keyCode,
            UInt16(kUCKeyActionDown),
            modifierState,
            keyboardType,
            OptionBits(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState,
            maxStringLength,
            &actualStringLength,
            &unicodeString
        )
        guard result == noErr, actualStringLength > 0 else { return nil }
        let str = String(utf16CodeUnits: unicodeString, count: actualStringLength)
        return str.first
    }

    // MARK: - Bundled Fallback Tables

    private static func fallbackTables() -> (enToRu: [Character: Character], ruToEn: [Character: Character]) {
        let pairs: [(Character, Character)] = [
            ("q", "й"), ("w", "ц"), ("e", "у"), ("r", "к"), ("t", "е"),
            ("y", "н"), ("u", "г"), ("i", "ш"), ("o", "щ"), ("p", "з"),
            ("[", "х"), ("]", "ъ"), ("a", "ф"), ("s", "ы"), ("d", "в"),
            ("f", "а"), ("g", "п"), ("h", "р"), ("j", "о"), ("k", "л"),
            ("l", "д"), (";", "ж"), ("'", "э"), ("z", "я"), ("x", "ч"),
            ("c", "с"), ("v", "м"), ("b", "и"), ("n", "т"), ("m", "ь"),
            (",", "б"), (".", "ю"), ("`", "ё"),

            ("Q", "Й"), ("W", "Ц"), ("E", "У"), ("R", "К"), ("T", "Е"),
            ("Y", "Н"), ("U", "Г"), ("I", "Ш"), ("O", "Щ"), ("P", "З"),
            ("{", "Х"), ("}", "Ъ"), ("A", "Ф"), ("S", "Ы"), ("D", "В"),
            ("F", "А"), ("G", "П"), ("H", "Р"), ("J", "О"), ("K", "Л"),
            ("L", "Д"), (":", "Ж"), ("\"", "Э"), ("Z", "Я"), ("X", "Ч"),
            ("C", "С"), ("V", "М"), ("B", "И"), ("N", "Т"), ("M", "Ь"),
            ("<", "Б"), (">", "Ю"), ("~", "Ё")
        ]

        var enToRu: [Character: Character] = [:]
        var ruToEn: [Character: Character] = [:]
        for (en, ru) in pairs {
            enToRu[en] = ru
            ruToEn[ru] = en
        }
        return (enToRu, ruToEn)
    }
}
