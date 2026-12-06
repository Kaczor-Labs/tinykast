import Foundation

/// The focused element's pid and role through injected AX calls, so a suite can record them.
struct PasteImageFocusReader<Element> {
    static var elementTimeout: Float { 1 }

    let systemWide: () -> Element
    let setTimeout: (Element, Float) -> Void
    let focused: (Element) -> Element?
    let pid: (Element) -> Int32?
    let role: (Element) -> String?

    /// The system-wide element keeps its default: a timeout on it caps every AX call in the process.
    func read() -> PasteImageFocus? {
        guard let focused = focused(systemWide()), let pid = pid(focused) else { return nil }
        setTimeout(focused, Self.elementTimeout)
        return PasteImageFocus(pid: pid, role: role(focused))
    }
}
