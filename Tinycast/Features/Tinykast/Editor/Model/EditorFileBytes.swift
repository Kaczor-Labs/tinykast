import Foundation

/// A file's bytes as editable text, with what a save needs to write the same bytes back.
struct EditorFileBytes: Sendable, Equatable {
    enum Refusal: Error, Equatable { case binary }

    /// LF only; `lineEnding` remembers what the file had.
    var text: String
    var hasBOM: Bool
    var lineEnding: EditorLineEnding
    /// Only strict UTF-8 round-trips, so anything else is shown and never written.
    var isEditable: Bool

    private static let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
    private static let lf: UInt8 = 0x0A
    private static let cr: UInt8 = 0x0D

    static func decode(_ data: Data) throws(Refusal) -> EditorFileBytes {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let text = String(data: data, encoding: .utf16) ?? String(decoding: data, as: UTF8.self)
            let lines = text.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
            return EditorFileBytes(text: lines, hasBOM: false, lineEnding: .lf, isEditable: false)
        }
        guard !data.prefix(EditorSizePolicy.binarySniffLength).contains(0) else { throw .binary }
        let hasBOM = data.starts(with: bom)
        let source = hasBOM ? data.dropFirst(bom.count) : data[...]
        var counts = (lf: 0, crlf: 0, cr: 0)
        var units = [UInt8]()
        units.reserveCapacity(source.count)
        var pendingCR = false
        for byte in source {
            if pendingCR {
                pendingCR = false
                if byte == lf {
                    counts.crlf += 1
                    continue
                }
                counts.cr += 1
            }
            if byte == cr {
                pendingCR = true
                units.append(lf)
            } else {
                if byte == lf { counts.lf += 1 }
                units.append(byte)
            }
        }
        if pendingCR { counts.cr += 1 }
        let ending = EditorLineEnding.census(lf: counts.lf, crlf: counts.crlf, cr: counts.cr)
        if let text = String(validating: units, as: UTF8.self) {
            return EditorFileBytes(text: text, hasBOM: hasBOM, lineEnding: ending, isEditable: true)
        }
        return EditorFileBytes(
            text: String(decoding: units, as: UTF8.self), hasBOM: hasBOM, lineEnding: ending, isEditable: false)
    }

    /// A terminator pasted into the buffer is written as the file's own, like every other line.
    static func encode(_ text: String, hasBOM: Bool, lineEnding: EditorLineEnding) -> Data {
        let ending = lineEnding.bytes
        var bytes = hasBOM ? bom : []
        bytes.reserveCapacity(text.utf8.count + bom.count)
        var pendingCR = false
        for byte in text.utf8 {
            if pendingCR {
                pendingCR = false
                if byte == lf { continue }
            }
            if byte == cr {
                pendingCR = true
                bytes.append(contentsOf: ending)
            } else if byte == lf {
                bytes.append(contentsOf: ending)
            } else {
                bytes.append(byte)
            }
        }
        return Data(bytes)
    }
}
