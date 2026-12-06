import Foundation

/// Words and characters of the raw source, counted one way on every platform.
struct EditorTextStats: Sendable, Equatable {
    var words = 0
    var characters = 0

    /// Characters are grapheme clusters without line feeds; a word is a run with a letter or digit.
    static func count(_ text: String) -> EditorTextStats {
        var stats = EditorTextStats()
        for character in text where character != "\n" && character != "\r\n" { stats.characters += 1 }
        var counted = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                counted = false
                continue
            }
            if !counted, isLetterOrNumber(scalar) {
                counted = true
                stats.words += 1
            }
        }
        return stats
    }

    private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }
}
