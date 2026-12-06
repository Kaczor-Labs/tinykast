import AppKit

/// What a secret write needs of a pasteboard, so a suite can record every call in order.
@MainActor
protocol SecretPasteboardTarget: AnyObject {
    var changeCount: Int { get }
    @discardableResult func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int
    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool
    @discardableResult func clearContents() -> Int
}

extension NSPasteboard: SecretPasteboardTarget {}

/// A secret on the clipboard: on this Mac only, and marked so no clipboard manager keeps it.
enum SecretPasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let sensitiveType = NSPasteboard.PasteboardType("com.apple.is-sensitive")
    static let markers = [concealedType, transientType, sensitiveType]

    /// One item after `.currentHostOnly`; `declareTypes` would clear again and let it sync to other devices.
    @MainActor
    static func write(_ text: String, to board: any SecretPasteboardTarget) -> Bool {
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
              markers.allSatisfy({ item.setData(Data(), forType: $0) }) else { return false }
        board.prepareForNewContents(with: .currentHostOnly)
        return board.writeObjects([item])
    }

    /// The write between the app's clipboard hooks, so history skips it; the change count it landed at.
    @MainActor
    static func copy(_ text: String, to board: any SecretPasteboardTarget, services: TinykastServices) -> Int? {
        services.prepareClipboardWrite()
        guard write(text, to: board) else { return nil }
        let changeCount = board.changeCount
        services.didWriteClipboard(changeCount)
        return changeCount
    }
}
