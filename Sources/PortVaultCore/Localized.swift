import Foundation

/// UI text in the language picked in Settings, or the one macOS chose for the app.
///
/// The Chinese literals in the sources double as lookup keys (zh-Hans is the source
/// language), so `Localized.text("连接超时")` is "连接超时" in Chinese and looks up the
/// English table otherwise. Every string shown to the user goes through here, which is
/// what makes switching language take effect without restarting the app.
public enum Localized {
    private static let lock = NSLock()
    private static var overrideLanguage: String?
    private static var overrideBundle: Bundle?
    private static var overrideLocale: Locale?
    /// Sees every key as it is looked up. Only tests set this.
    private static var observer: ((String) -> Void)?

    /// `nil` follows the system language; otherwise a localization such as "en" or "zh-Hans".
    /// `lprojDirectory` points somewhere other than the app bundle (tests, tooling).
    public static func setOverride(_ language: String?, lprojDirectory: URL? = nil) {
        lock.lock()
        defer { lock.unlock() }
        overrideLanguage = language
        overrideBundle = language.flatMap { code in
            let path = lprojDirectory?.path ?? Bundle.main.path(forResource: code, ofType: "lproj")
            return path.flatMap { Bundle(path: $0) }
        }
        overrideLocale = language.map { Locale(identifier: $0) }
    }

    /// Calls `observer` with each key looked up from now on. Tests use it to tell which
    /// sentences an exercise actually produced.
    static func setLookupObserver(_ observer: ((String) -> Void)?) {
        lock.lock()
        defer { lock.unlock() }
        self.observer = observer
    }

    /// The language the UI is shown in, e.g. "zh-Hans" or "en".
    public static var language: String {
        lock.lock()
        defer { lock.unlock() }
        return overrideLanguage ?? Bundle.main.preferredLocalizations.first ?? "zh-Hans"
    }

    /// True when the app's own text is English, whatever language macOS itself uses.
    public static var isEnglish: Bool { language.hasPrefix("en") }

    /// The locale SwiftUI should resolve its own strings and formats in; nil leaves that
    /// to the app bundle.
    public static var locale: Locale? {
        lock.lock()
        defer { lock.unlock() }
        return overrideLocale
    }

    static func lookup(_ key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        // Called under the lock, so the observer must not look anything up itself.
        observer?(key)
        guard let overrideBundle else { return Bundle.main.localizedString(forKey: key, value: nil, table: nil) }
        return overrideBundle.localizedString(forKey: key, value: nil, table: nil)
    }

    public static func text(_ value: LocalizedText) -> String {
        value.resolved
    }
}

/// A Chinese literal with optional interpolations, resolved through the strings tables.
///
///     Localized.text("已复制 \(name) 的公钥")
///
/// Every interpolation becomes `%@` in the key and is substituted as text when resolved,
/// so a translation can never crash on an argument of an unexpected type.
///
/// English plurals: mark the deciding number with `plural: true` and give the translation a
/// `#one` variant. `Localized.text("已移除 \(count, plural: true) 条记录")` looks up
/// "已移除 %@ 条记录#one" when the count is 1 and falls back to the plain key otherwise.
public struct LocalizedText: ExpressibleByStringInterpolation {
    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var arguments: [String] = []
        var pluralIndex: Int?

        public init(literalCapacity: Int, interpolationCount: Int) {
            key.reserveCapacity(literalCapacity)
            arguments.reserveCapacity(interpolationCount)
        }

        public mutating func appendLiteral(_ literal: String) {
            key += literal
        }

        public mutating func appendInterpolation(_ value: String) {
            key += "%@"
            arguments.append(value)
        }

        public mutating func appendInterpolation(_ value: Int) {
            key += "%@"
            arguments.append(String(value))
        }

        /// The number that decides between singular and plural in English.
        public mutating func appendInterpolation(_ value: Int, plural: Bool) {
            if plural { pluralIndex = arguments.count }
            appendInterpolation(value)
        }

        public mutating func appendInterpolation<T>(_ value: T) {
            appendInterpolation(String(describing: value))
        }
    }

    private let key: String
    private let arguments: [String]
    private let pluralIndex: Int?

    public init(stringLiteral value: String) {
        key = value
        arguments = []
        pluralIndex = nil
    }

    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
        pluralIndex = stringInterpolation.pluralIndex
    }

    /// The localized format with `%@` (and `%1$@`-style positional) placeholders replaced.
    public var resolved: String {
        var format = Localized.lookup(key)
        if let pluralIndex, arguments.indices.contains(pluralIndex), arguments[pluralIndex] == "1" {
            // Chinese has no plural form, so its table carries no variants and this falls through.
            let singular = key + "#one"
            if Localized.lookup(singular) != singular { format = Localized.lookup(singular) }
        }
        return LocalizedText.fill(format, with: arguments)
    }

    /// `%%` (a literal percent sign) and the `%@` / `%2$@` placeholders. Anything else that
    /// starts with `%`, such as "100% of" or an ssh host pattern, is ordinary text.
    private static let placeholder = try! NSRegularExpression(pattern: "%%|%(?:\\d+\\$)?@")

    static func fill(_ format: String, with arguments: [String]) -> String {
        // Fast path: nothing to substitute.
        guard format.contains("%") else { return format }
        let range = NSRange(format.startIndex..., in: format)
        var result = ""
        var cursor = format.startIndex
        var next = 0
        for match in placeholder.matches(in: format, range: range) {
            guard let matchRange = Range(match.range, in: format) else { continue }
            result += format[cursor..<matchRange.lowerBound]
            let token = format[matchRange]
            if token == "%%" {
                result += "%"
            } else {
                // `%2$@` names its argument; `%@` takes the next one.
                let digits = token.dropFirst().prefix(while: \.isNumber)
                let index = digits.isEmpty
                    ? (next < arguments.count ? next : nil)
                    : Int(digits).flatMap { arguments.indices.contains($0 - 1) ? $0 - 1 : nil }
                if let index {
                    // Arguments are inserted as they are; nothing in them is ever read as a placeholder.
                    result += arguments[index]
                    next = index + 1
                } else {
                    result += token  // a missing argument leaves the placeholder visible
                }
            }
            cursor = matchRange.upperBound
        }
        result += format[cursor...]
        return result
    }
}
