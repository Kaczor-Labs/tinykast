import Foundation

/// The backlight in whole percent: what a typed level means, and what a toggle sets next.
nonisolated enum KeyboardBacklightEngine {
    static let fallback = 50

    /// Nil unless the text is a whole number from 0 to 100, with an optional percent sign after it.
    static func percent(_ text: String) -> Int? {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasSuffix("%") { digits = digits.dropLast().trimmingCharacters(in: .whitespaces) }
        guard !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(digits),
            value <= 100
        else { return nil }
        return value
    }

    /// Off from any light; from off, the remembered level, or the fallback when that is no level.
    static func toggled(from current: Int, remembered: String?) -> Int {
        guard current == 0 else { return 0 }
        guard let level = remembered.flatMap({ Int($0) }), (1...100).contains(level) else { return fallback }
        return level
    }
}
