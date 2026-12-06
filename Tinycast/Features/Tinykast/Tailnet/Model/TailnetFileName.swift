import Foundation

/// A file name the receiving daemon accepts and no folder is surprised by, in both directions.
enum TailnetFileName {
    static let fallback = "file"
    static let maxBytes = 255
    /// A longer ending is no extension, so it is cut like the rest of the name.
    private static let maxExtensionBytes = 32
    private static let forbidden: Set<Character> = ["/", "\\", ":", "*", "\"", "<", ">", "|"]
    /// The daemon keeps these endings for its own partial and deleted files.
    private static let reserved = [".partial", ".deleted"]

    static func sanitize(_ name: String) -> String {
        let graphic = String(String.UnicodeScalarView(
            name.precomposedStringWithCanonicalMapping.unicodeScalars.filter(isGraphic)))
        var clean = String(graphic.map { forbidden.contains($0) ? "_" : $0 })
            .trimmingCharacters(in: .whitespaces)
        clean = escaped(cut(escaped(clean, within: .max)), within: maxBytes)
        return clean.isEmpty ? fallback : clean
    }

    /// Run again after the cut, which can end a name on a reserved ending it did not have before.
    private static func escaped(_ name: String, within limit: Int) -> String {
        var name = name
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }
        guard reserved.contains(where: { name.lowercased().hasSuffix($0) }) else { return name }
        if name.utf8.count >= limit { name.removeLast() }
        return name + "_"
    }

    /// Letters, marks, numbers, punctuation, symbols and plain spaces: what Go calls graphic.
    private static func isGraphic(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: false
        default: true
        }
    }

    /// At most `maxBytes` of UTF-8, taken from the stem so the extension survives.
    private static func cut(_ name: String) -> String {
        guard name.utf8.count > maxBytes else { return name }
        var stem = name
        var suffix = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex, name[dot...].utf8.count <= maxExtensionBytes {
            stem = String(name[..<dot])
            suffix = String(name[dot...])
        }
        while stem.utf8.count + suffix.utf8.count > maxBytes { stem.removeLast() }
        return (stem + suffix).trimmingCharacters(in: .whitespaces)
    }
}
