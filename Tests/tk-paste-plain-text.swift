import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct PastePlainTextTests {
    /// A pasteboard whose change count moves on every write, as `NSPasteboard` does.
    @MainActor
    private final class Board: PlainPasteBoard {
        var items: [[PlainPasteEntry]] = []
        var changeCount = 0
        let ownMarker = "com.tinycast.internal"

        var types: [String] { items.flatMap { $0.map(\.type) } }
        var string: String? { entry("public.utf8-plain-text") }
        func rtfText() -> String? { entry("public.rtf") }
        func rtfdText() -> String? { nil }
        func htmlText() -> String? { entry("public.html") }
        var itemTypes: [[String]] { items.map { $0.map(\.type) } }

        func data(item: Int, type: String) -> Data? { items[item].first { $0.type == type }?.data }

        func write(_ items: [[PlainPasteEntry]], ifChangeCount expected: Int) -> PlainPasteWrite {
            guard changeCount == expected else { return .superseded }
            self.items = items
            changeCount += 1
            return .written(changeCount: changeCount)
        }

        private func entry(_ type: String) -> String? {
            items.lazy.flatMap { $0 }.first { $0.type == type }.map { String(decoding: $0.data, as: UTF8.self) }
        }
    }

    private final class Timer: PlainPasteTimer {
        let due: ContinuousClock.Instant
        let work: @MainActor () -> Void
        var isCancelled = false

        init(due: ContinuousClock.Instant, work: @escaping @MainActor () -> Void) {
            self.due = due
            self.work = work
        }

        func cancel() { isCancelled = true }
    }

    /// The desk a paste lands on; `shortcutBound` is a Carbon hotkey on ⌘V that catches a posted ⌘V.
    @MainActor
    private final class Desk {
        let board = Board()
        var now = ContinuousClock.now
        var timers: [Timer] = []
        var trusted = true
        var shortcutBound = true
        var canRelease = true
        var posts = 0
        var echoes = 0
        var pasted: [String?] = []
        var messages: [String] = []
        weak var module: PastePlainTextModule?

        /// Runs due timers in order; the cap stops a paste that keeps re-arming itself.
        func fireAll(cap: Int = 200) {
            for _ in 0..<cap {
                guard let next = timers.filter({ !$0.isCancelled }).min(by: { $0.due < $1.due }) else { return }
                timers.removeAll { $0 === next }
                now = max(now, next.due)
                next.work()
            }
        }
    }

    private static let styled: [[PlainPasteEntry]] = [[
        .init(type: "public.html", data: Data("<b>Hi</b>".utf8)), .init(type: "public.rtf", data: Data("Hi".utf8)),
        .init(type: "public.utf8-plain-text", data: Data("Hi".utf8)),
    ]]

    private let desk = Desk()
    private let scratch: ScratchDefaults
    private let module: PastePlainTextModule

    init() throws {
        scratch = try ScratchDefaults("tinykast-paste-plain")
        let desk = desk
        var feedback = TinykastFeedback()
        feedback.message = { text, _ in desk.messages.append(text) }
        var services = TinykastServices()
        services.releaseShortcut = { _ in
            guard desk.canRelease else { return {} }
            desk.shortcutBound = false
            return { desk.shortcutBound = true }
        }
        let context = TinykastContext(
            switchStore: TinykastSwitchStore(defaults: scratch.defaults, switches: PastePlainTextAddon.switches),
            values: TinykastValueStore(defaults: scratch.defaults), feedback: feedback, services: services,
            hub: .unavailable, now: { Date(timeIntervalSince1970: 0) }, onTapsChanged: {}, onCommandsChanged: {})
        module = PastePlainTextModule(
            context: context,
            system: PastePlainTextSystem(
                makeBoard: { desk.board },
                postCommandV: {
                    desk.posts += 1
                    guard desk.shortcutBound else { return desk.pasted.append(desk.board.string) }
                    desk.echoes += 1
                    desk.module?.paste()
                },
                ensureAccessibility: { desk.trusted },
                whenModifiersUp: { _, work in
                    let timer = Timer(due: desk.now, work: work)
                    desk.timers.append(timer)
                    return timer
                },
                pressMatchStyle: { false },
                now: { desk.now },
                after: { delay, work in
                    let timer = Timer(due: desk.now + delay, work: work)
                    desk.timers.append(timer)
                    return timer
                }))
        desk.module = module
        desk.board.items = Self.styled
        module.start()
    }

    @Test func aShortcutOnCommandVPastesPlainTextOnceAndComesBack() {
        module.paste()
        desk.fireAll()
        #expect(desk.posts == 1 && desk.echoes == 0)
        #expect(desk.pasted == ["Hi"])
        #expect(desk.shortcutBound)
        #expect(desk.board.items == Self.styled)
    }

    @Test func aCommandVTheShortcutStillCatchesNeverLoops() {
        desk.canRelease = false
        module.paste()
        desk.fireAll()
        #expect(desk.posts == 1 && desk.echoes == 1)
        #expect(desk.board.items == Self.styled)
    }

    @Test func stoppingMidPasteGivesTheShortcutBack() {
        module.paste()
        while desk.posts == 0, !desk.timers.allSatisfy(\.isCancelled) {
            desk.fireAll(cap: 1)
        }
        #expect(!desk.shortcutBound)
        module.stop(reason: .disabled)
        #expect(desk.shortcutBound)
        #expect(desk.board.items == Self.styled)
    }

    @Test func withoutAccessibilityNothingIsPastedAndItSaysSo() {
        desk.trusted = false
        module.paste()
        desk.fireAll()
        #expect(desk.posts == 0)
        #expect(desk.messages == [String(localized: "Allow Accessibility access to paste.", table: "Tinykast")])
    }

    @Test func richTextWithoutAPlainTypeStillPastesItsText() {
        let text = PlainPastePolicy.text(
            types: ["public.rtf"], string: { nil }, rtf: { "Hi" }, rtfd: { nil }, html: { nil })
        #expect(text == "Hi")
        let files = PlainPastePolicy.text(
            types: ["public.file-url", "public.utf8-plain-text"], string: { "/tmp/a" }, rtf: { nil }, rtfd: { nil },
            html: { nil })
        #expect(files == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aReleaseWhileThisAppIsFrontmostEndsTheWait() async throws {
        let (fired, done) = AsyncStream<Void>.makeStream()
        let release = ModifierRelease(cap: .seconds(3_600), held: true) { done.finish() }
        defer { release.cancel() }
        let event = try #require(NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55))

        NSApp.postEvent(event, atStart: false)

        for await _ in fired {}
    }
}
