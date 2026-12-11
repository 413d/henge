import Carbon
import Foundation

protocol InputSourceSwitching {
    var currentInputSourceID: String? { get }
    func selectInputSource(for layout: Layout)
    func selectInputSource(id: String)
}

final class SystemInputSourceSwitcher: InputSourceSwitching {
    init() {}

    var currentInputSourceID: String? {
        onMainThread {
            guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
                return nil
            }
            return Self.sourceID(of: source)
        }
    }

    func selectInputSource(for layout: Layout) {
        let languagePrefix = layout == .russian ? "ru" : "en"
        onMainThread {
            if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
               Self.languages(of: current).contains(where: { $0.hasPrefix(languagePrefix) }) {
                return
            }

            let sources = Self.enabledSelectableKeyboardSources()
            guard let target = sources.first(where: { source in
                Self.languages(of: source).contains(where: { $0.hasPrefix(languagePrefix) })
            }) else {
                return
            }

            _ = TISSelectInputSource(target)
        }
    }

    func selectInputSource(id: String) {
        guard !id.isEmpty else { return }
        onMainThread {
            if let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
               Self.sourceID(of: current) == id {
                return
            }

            let sources = Self.enabledSelectableKeyboardSources()
            guard let target = sources.first(where: { Self.sourceID(of: $0) == id }) else {
                return
            }

            _ = TISSelectInputSource(target)
        }
    }

    private func onMainThread<T>(_ work: () -> T) -> T {
        if Thread.isMainThread {
            return work()
        }
        return DispatchQueue.main.sync(execute: work)
    }

    private static func enabledSelectableKeyboardSources() -> [TISInputSource] {
        let properties = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsEnabled: kCFBooleanTrue as Any,
            kTISPropertyInputSourceIsSelectCapable: kCFBooleanTrue as Any
        ] as CFDictionary
        return (TISCreateInputSourceList(properties, false)?.takeRetainedValue() as? [TISInputSource]) ?? []
    }

    private static func sourceID(of source: TISInputSource) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private static func languages(of source: TISInputSource) -> [String] {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) else {
            return []
        }
        let cfArray = Unmanaged<CFArray>.fromOpaque(ptr).takeUnretainedValue()
        return (cfArray as? [String]) ?? []
    }
}
