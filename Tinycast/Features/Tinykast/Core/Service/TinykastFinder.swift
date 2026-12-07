import AppKit
import CoreServices

/// Finder's selection and front folder over Apple events, sent off the caller's actor.
nonisolated enum TinykastFinder {
    static let bundleID = "com.apple.finder"
    /// Long enough to answer the first-use Automation prompt before the read gives up.
    static let timeout: TimeInterval = 30

    /// The selected items as file URLs in Finder's order, read in one event; empty for none.
    @concurrent
    static func selection() async throws -> [URL] {
        let selection = property("sele", of: .null())
        let direct = try send(get(selection, as: "alst"))
        if direct.status == 0 {
            let aliases = items(direct.answer)
            let urls = aliases.compactMap(\.fileURLValue)
            if urls.count == aliases.count { return urls }
        } else if direct.status != TinykastFinderStatus.coercionFailed, try !TinykastFinderStatus.check(direct.status) {
            return []
        }
        let references = try send(get(selection))
        guard try TinykastFinderStatus.check(references.status) else { return [] }
        return try items(references.answer).compactMap { reference in
            let link = try send(get(property("pURL", of: reference)))
            guard try TinykastFinderStatus.check(link.status) else { return nil }
            return link.answer?.stringValue.flatMap(URL.init(string:))
        }.filter(\.isFileURL)
    }

    /// The folder Finder's front window shows; nil with no window or no folder there.
    @concurrent
    static func frontFolder() async throws -> URL? {
        let window = specifier("brow", "indx", NSAppleEventDescriptor(int32: 1), from: .null())
        let reply = try send(get(property("pURL", of: property("fvtg", of: window))))
        guard try TinykastFinderStatus.check(reply.status) else { return nil }
        return reply.answer?.stringValue.flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0 : nil }
    }

    private static func send(_ event: NSAppleEventDescriptor) throws -> (answer: NSAppleEventDescriptor?, status: Int) {
        try Task.checkCancellation()
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: timeout)
        } catch {
            return (nil, (error as NSError).code)
        }
        try Task.checkCancellation()
        let status = Int(reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0)
        return (reply.paramDescriptor(forKeyword: code("----")), status)
    }

    private static func items(_ answer: NSAppleEventDescriptor?) -> [NSAppleEventDescriptor] {
        guard let answer else { return [] }
        guard answer.descriptorType == code("list") else { return [answer] }
        return (0..<answer.numberOfItems).compactMap { answer.atIndex($0 + 1) }
    }

    private static func get(_ object: NSAppleEventDescriptor, as type: String? = nil) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: code("core"), eventID: code("getd"),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID), returnID: -1, transactionID: 0)
        event.setParam(object, forKeyword: code("----"))
        if let type { event.setParam(NSAppleEventDescriptor(typeCode: code(type)), forKeyword: code("rtyp")) }
        return event
    }

    private static func property(_ name: String, of owner: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier("prop", "prop", NSAppleEventDescriptor(typeCode: code(name)), from: owner)
    }

    private static func specifier(
        _ want: String, _ form: String, _ selector: NSAppleEventDescriptor, from owner: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(want)), forKeyword: code("want"))
        record.setDescriptor(owner, forKeyword: code("from"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(selector, forKeyword: code("seld"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    private static func code(_ text: String) -> OSType {
        text.utf8.reduce(0) { ($0 << 8) | OSType($1) }
    }

    /// What a Finder question that failed tells the user; a refusal offers Automation settings.
    @MainActor
    static func reportFailure(
        _ error: any Error, feedback: TinykastFeedback, openSettings: @escaping @MainActor @Sendable () -> Void
    ) {
        switch error {
        case is CancellationError:
            return
        case let failure as TinykastFinderStatus.Failure where failure == .refused:
            let open = String(localized: "Open System Settings", table: "Tinykast")
            let title = String(localized: "Allow Automation access for Finder.", table: "Tinykast")
            Task { if await feedback.confirm(title, nil, open) { openSettings() } }
        case let failure as TinykastFinderStatus.Failure where failure == .timedOut:
            feedback.message(String(localized: "Finder did not answer.", table: "Tinykast"), .danger)
        default:
            feedback.message(String(localized: "Unavailable", table: "Tinykast"), .danger)
        }
    }

    /// Opens Privacy & Security › Automation, where a refused Finder read is allowed.
    @MainActor
    static func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
