import AppKit
import Foundation
import Observation
import Testing

@testable import Tinycast

/// A board that records every call in order; another app's copy is one more change.
@MainActor
@Observable
final class BitwardenFakeBoard: SecretPasteboardTarget {
    private(set) var log: [String] = []
    private(set) var changeCount = 0
    private(set) var contents: [String: Data] = [:]

    var string: String? { contents[NSPasteboard.PasteboardType.string.rawValue].map { String(decoding: $0, as: UTF8.self) } }

    func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int {
        log.append(options == .currentHostOnly ? "prepare:currentHostOnly" : "prepare:\(options.rawValue)")
        changeCount += 1
        contents = [:]
        return changeCount
    }

    func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
        log.append("write")
        for case let item as NSPasteboardItem in objects {
            for type in item.types { contents[type.rawValue] = item.data(forType: type) }
        }
        return true
    }

    func clearContents() -> Int {
        log.append("clear")
        changeCount += 1
        contents = [:]
        return changeCount
    }

    func anotherAppCopies() {
        changeCount += 1
        contents = [NSPasteboard.PasteboardType.string.rawValue: Data("someone else".utf8)]
    }
}

/// What the app's clipboard hooks and pills were told, in order.
@MainActor
@Observable
final class BitwardenHookLog {
    var lines: [String] = []
}

/// M2 and M3: concealed, this-Mac-only writes, Paste Plain Text's guard and the clear decision.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BitwardenPasteboardTests {
    private static let t0 = ContinuousClock.now

    @Test func aSecretIsOneItemWrittenAfterCurrentHostOnlyAndNeverDeclared() {
        let board = BitwardenFakeBoard()
        let hooks = BitwardenHookLog()
        var services = TinykastServices()
        services.prepareClipboardWrite = { hooks.lines.append("prepare") }
        services.didWriteClipboard = { hooks.lines.append("did:\($0)") }

        let changeCount = SecretPasteboard.copy("fixture-secret", to: board, services: services)

        #expect(board.log == ["prepare:currentHostOnly", "write"])
        #expect(changeCount == board.changeCount && hooks.lines == ["prepare", "did:\(board.changeCount)"])
        #expect(board.string == "fixture-secret")
        #expect(Set(board.contents.keys) == Set(["public.utf8-plain-text"] + SecretPasteboard.markers.map(\.rawValue)))
    }

    @Test func aPrivateBoardHoldsTheStringAndAllThreeMarkers() {
        let board = NSPasteboard(name: .init("tinykast-bitwarden-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        #expect(SecretPasteboard.write("fixture-secret", to: board))
        let types = Set(board.types ?? [])
        #expect(types.isSuperset(of: [.string] + SecretPasteboard.markers))
        #expect(board.string(forType: .string) == "fixture-secret")
        #expect(board.pasteboardItems?.count == 1)
    }

    @Test func theRawMarkerSetsMatchClipboardHistory() {
        let history = Set(ClipboardManager.sensitiveTypes.map(\.rawValue))
        #expect(PlainPastePolicy.sensitiveTypes == history)
        #expect(Set(SecretPasteboard.markers.map(\.rawValue)) == history)
    }

    @Test(arguments: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.apple.is-sensitive"])
    func plainPasteLeavesASecretToANormalPaste(_ marker: String) {
        func text(_ types: [String]) -> String? {
            PlainPastePolicy.text(types: types, string: { "fixture-secret" }, rtf: { nil }, rtfd: { nil }, html: { nil })
        }
        #expect(text(["public.utf8-plain-text", marker]) == nil)
        #expect(text(["public.utf8-plain-text"]) == "fixture-secret")
    }

    @Test func theStoredDelayIsTwentySecondsByDefaultClampedOrNever() {
        #expect(ClipboardClearPolicy.seconds(stored: nil) == 20)
        #expect(ClipboardClearPolicy.seconds(stored: "never") == nil)
        #expect(ClipboardClearPolicy.seconds(stored: "45") == 45)
        #expect(ClipboardClearPolicy.seconds(stored: "5") == 10)
        #expect(ClipboardClearPolicy.seconds(stored: "500") == 120)
        #expect(ClipboardClearPolicy.seconds(stored: "junk") == 20)
    }

    @Test func ourCopyClearsAtItsDeadlineAndANewerCopyIsLeftAlone() {
        var policy = ClipboardClearPolicy()
        let deadline = policy.arm(changeCount: 5, now: Self.t0, seconds: 20)
        let early = policy.shouldClear(changeCount: 5, now: Self.t0 + .seconds(19), force: false)
        let due = policy.shouldClear(changeCount: 5, now: Self.t0 + .seconds(20), force: false)
        #expect(deadline == Self.t0 + .seconds(20) && !early && due && policy.armed == nil)

        _ = policy.arm(changeCount: 7, now: Self.t0, seconds: 20)
        let newer = policy.shouldClear(changeCount: 8, now: Self.t0 + .seconds(20), force: false)
        let again = policy.shouldClear(changeCount: 7, now: Self.t0 + .seconds(20), force: true)
        #expect(!newer && !again && policy.armed == nil)
    }

    @Test func neverWaitsForALockOrQuitAndThenStillChecksTheChangeCount() {
        var policy = ClipboardClearPolicy()
        let deadline = policy.arm(changeCount: 3, now: Self.t0, seconds: nil)
        let timed = policy.shouldClear(changeCount: 3, now: Self.t0 + .seconds(3600), force: false)
        let locked = policy.shouldClear(changeCount: 3, now: Self.t0, force: true)
        #expect(deadline == nil && !timed && locked)
        _ = policy.arm(changeCount: 3, now: Self.t0, seconds: nil)
        let newer = policy.shouldClear(changeCount: 4, now: Self.t0, force: true)
        #expect(!newer)
    }
}
