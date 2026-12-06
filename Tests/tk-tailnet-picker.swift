import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Tinycast

struct TailnetPickerStateTests {
    static func peers(_ count: Int) -> [TailnetPeer] {
        (1...max(1, count)).prefix(count).map {
            TailnetPeer(
                id: "n\($0)", name: $0 % 2 == 0 ? "linux-\($0)" : "mac-\($0)", os: $0 % 2 == 0 ? "linux" : "macOS",
                address: "192.0.2.\($0)", isRelayed: false)
        }
    }

    @Test func arrowsMoveTheSelectionAndStopAtBothEnds() {
        var state = TailnetPickerState(peers: Self.peers(3))

        #expect(state.handle(.up) == .open && state.selection == 0)
        #expect(state.handle(.down) == .open && state.selection == 1)
        _ = state.handle(.down)
        #expect(state.handle(.down) == .open && state.selection == 2)
        #expect(state.handle(.up) == .open && state.selected?.id == "n2")
    }

    @Test func returnPicksTheSelectedRowAndEscapeCancels() {
        var state = TailnetPickerState(peers: Self.peers(3))
        _ = state.handle(.down)

        #expect(state.handle(.confirm) == .picked(Self.peers(3)[1]))
        #expect(state.handle(.cancel) == .cancelled)
    }

    @Test func aDigitPicksItsRowUntilAFilterBegins() {
        var state = TailnetPickerState(peers: Self.peers(3))

        #expect(state.handle(.text("2")) == .picked(Self.peers(3)[1]))
        #expect(state.handle(.text("9")) == .open && state.query == "9")
        _ = state.handle(.delete)
        _ = state.handle(.text("mac-"))
        #expect(state.handle(.text("3")) == .open && state.visible.map(\.id) == ["n3"])
    }

    @Test func typingFiltersToAllSomeOrNoneAndDeleteWidensAgain() {
        var state = TailnetPickerState(peers: Self.peers(4))
        _ = state.handle(.down)

        _ = state.handle(.text("-"))
        #expect(state.visible.count == 4 && state.selection == 0)
        _ = state.handle(.text("L"))
        #expect(state.visible.isEmpty)
        _ = state.handle(.delete)
        _ = state.handle(.delete)
        _ = state.handle(.text("LIN"))
        #expect(state.visible.map(\.id) == ["n2", "n4"])
        _ = state.handle(.down)
        #expect(state.handle(.confirm) == .picked(Self.peers(4)[3]))
        _ = state.handle(.text("zz"))
        #expect(state.visible.isEmpty && state.selected == nil && state.handle(.confirm) == .open)
        _ = state.handle(.delete)
        _ = state.handle(.delete)
        #expect(state.visible.count == 2)
    }

    @Test(arguments: [0, 1, 40])
    func noneOneAndManyDevicesAllStayInBounds(_ count: Int) {
        var state = TailnetPickerState(peers: Self.peers(count))

        for _ in 0..<60 { _ = state.handle(.down) }

        #expect(state.selection == max(0, count - 1))
        #expect(state.selected?.id == (count == 0 ? nil : "n\(count)"))
        #expect(state.handle(.confirm) == (count == 0 ? .open : .picked(Self.peers(count)[count - 1])))
    }

    @Test func aRowShowsItsDigitOnlyWhileThatDigitWouldPickIt() {
        var state = TailnetPickerState(peers: Self.peers(12))

        #expect((0..<12).map { state.shortcut(at: $0) } == [1, 2, 3, 4, 5, 6, 7, 8, 9, nil, nil, nil])
        _ = state.handle(.text("mac"))
        #expect(state.visible.count == 6 && (0..<6).allSatisfy { state.shortcut(at: $0) == nil })
    }

    @Test func aClickPicksOnlyARowThatIsListed() {
        var state = TailnetPickerState(peers: Self.peers(3))
        _ = state.handle(.text("mac"))

        #expect(state.pick("n3") == .picked(Self.peers(3)[2]))
        #expect(state.pick("n2") == .open)
    }

    @Test func keyDownsBecomePickerKeys() {
        #expect(TailnetPickerState.Key(keyCode: 126, characters: "\u{F700}") == .up)
        #expect(TailnetPickerState.Key(keyCode: 125, characters: "\u{F701}") == .down)
        #expect(TailnetPickerState.Key(keyCode: 36, characters: "\r") == .confirm)
        #expect(TailnetPickerState.Key(keyCode: 76, characters: "\u{3}") == .confirm)
        #expect(TailnetPickerState.Key(keyCode: 53, characters: "\u{1B}") == .cancel)
        #expect(TailnetPickerState.Key(keyCode: 51, characters: "\u{7F}") == .delete)
        #expect(TailnetPickerState.Key(keyCode: 46, characters: "m") == .text("m"))
        #expect(TailnetPickerState.Key(keyCode: 122, characters: "\u{F704}") == nil)
        #expect(TailnetPickerState.Key(keyCode: 48, characters: "\t") == nil)
        #expect(TailnetPickerState.Key(keyCode: 0, characters: nil) == nil)
    }
}

@MainActor
struct TailnetPickerSessionTests {
    private final class Answers {
        var given: [TailnetPeer?] = []
    }

    private static func keyDown(_ code: UInt16, _ characters: String = "", in window: NSWindow? = nil) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    @Test func arrowDownThenReturnOnTheKeyViewSendsToTheSecondDevice() throws {
        let answers = Answers()
        let peers = TailnetPickerStateTests.peers(3)
        let session = TailnetPickerSession(peers: peers, fileCount: 2) { answers.given.append($0) }
        let keys = TailnetPickerKeyView(session: session)

        keys.keyDown(with: try Self.keyDown(125))
        #expect(session.state.selected == peers[1] && answers.given.isEmpty)
        keys.keyDown(with: try Self.keyDown(36, "\r"))

        #expect(answers.given == [peers[1]])
    }

    @Test func escapeOnTheKeyViewCancelsAndALaterCloseAnswersNothingMore() throws {
        let answers = Answers()
        let session = TailnetPickerSession(peers: TailnetPickerStateTests.peers(3), fileCount: 1) {
            answers.given.append($0)
        }
        let keys = TailnetPickerKeyView(session: session)

        keys.keyDown(with: try Self.keyDown(53, "\u{1B}"))
        session.finish(nil)
        keys.keyDown(with: try Self.keyDown(36, "\r"))

        #expect(answers.given == [nil])
    }

    @Test func typingOnTheKeyViewFiltersTheList() throws {
        let session = TailnetPickerSession(peers: TailnetPickerStateTests.peers(4), fileCount: 1) { _ in }
        let keys = TailnetPickerKeyView(session: session)

        keys.keyDown(with: try Self.keyDown(37, "l"))

        #expect(session.state.query == "l" && session.state.visible.map(\.id) == ["n2", "n4"])
    }

    /// The picker's view in a window that is never put on screen.
    private static func mount(_ session: TailnetPickerSession) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: TailnetPicker.size), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: TailnetPickerView(session: session))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return window
    }

    @Test func theWindowSendsItsKeysToThePickerAndReturnPicksTheSecondDevice() throws {
        let answers = Answers()
        let peers = TailnetPickerStateTests.peers(30)
        let session = TailnetPickerSession(peers: peers, fileCount: 1) { answers.given.append($0) }
        let window = Self.mount(session)
        defer { window.close() }

        #expect(window.firstResponder is TailnetPickerKeyView)
        window.sendEvent(try Self.keyDown(125, in: window))
        window.sendEvent(try Self.keyDown(36, "\r", in: window))

        #expect(answers.given == [peers[1]])
    }

    @Test func closingTheWindowAnswersNothingOnce() {
        let answers = Answers()
        let session = TailnetPickerSession(peers: TailnetPickerStateTests.peers(2), fileCount: 1) {
            answers.given.append($0)
        }
        let window = Self.mount(session)

        window.close()
        window.close()

        #expect(answers.given == [nil])
    }

    @MainActor
    private final class Screen {
        var shows = 0
        var hides = 0
        let changes = AsyncStream<Void>.makeStream()
    }

    private static func picker(on screen: Screen) -> TailnetPicker {
        TailnetPicker(
            show: { _ in
                screen.shows += 1
                screen.changes.continuation.yield()
            },
            hide: {
                screen.hides += 1
                screen.changes.continuation.yield()
            })
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingASendThatWaitsAtThePickerClosesItAndEndsTheWait() async throws {
        let screen = Screen()
        let picker = Self.picker(on: screen)
        let peers = TailnetPickerStateTests.peers(2)

        let waiting = Task { await picker.pick(from: peers, fileCount: 1) }
        for await _ in screen.changes.stream { break }
        waiting.cancel()
        for await _ in screen.changes.stream { break }

        try #require(screen.shows == 1 && screen.hides == 1)
        #expect(await waiting.value == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSendCancelledBeforeItReachesThePickerNeverOpensIt() async {
        let screen = Screen()
        let picker = Self.picker(on: screen)
        let asked = AsyncStream<TailnetPeer?>.makeStream()

        let late = Task {
            asked.continuation.yield(await picker.pick(from: TailnetPickerStateTests.peers(2), fileCount: 1))
        }
        late.cancel()
        var answers: [TailnetPeer?] = []
        for await given in asked.stream {
            answers.append(given)
            break
        }

        #expect(answers == [nil] && screen.shows == 0)
    }

    @Test func aPickerWithNoWindowToShowAnswersNothing() async {
        let picker = TailnetPicker(makeWindow: nil)

        #expect(await picker.pick(from: TailnetPickerStateTests.peers(2), fileCount: 1) == nil)
    }
}
