import Foundation

/// Names for new notes: `Untitled.md`, then `Untitled 2.md`, never derived from the text.
enum EditorNoteNaming {
    static let pathExtension = "md"
    private static let stem = "Untitled"

    static func name(_ number: Int) -> String {
        number <= 1 ? "\(stem).\(pathExtension)" : "\(stem) \(number).\(pathExtension)"
    }

    /// The lowest number whose name is free; names compare as the default file system does.
    static func lowestFree(among existing: some Sequence<String>) -> Int {
        let taken = Set(existing.map { $0.lowercased() })
        var number = 1
        while taken.contains(name(number).lowercased()) { number += 1 }
        return number
    }
}
