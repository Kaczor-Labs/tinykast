import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct EditorShortcutTests {
    @Test func noChordMeansTwoThings() {
        let chords = EditorShortcutTable.all.map(\.chord)

        #expect(Set(chords).count == chords.count)
    }

    @Test func everyActionHasExactlyOneRow() {
        let actions = EditorShortcutTable.all.map(\.action)

        #expect(Set(actions).count == actions.count)
        #expect(Set(actions) == Set(EditorShortcutAction.allCases))
    }

    @Test func aReservedChordRoutesToNothing() {
        let reserved = [
            EditorChord(.mod, .character("l")), EditorChord([.mod, .shift], .character("c")),
            EditorChord(.mod, .character("/")), EditorChord([.mod, .shift], .character("t"))
        ]
        #expect(reserved.allSatisfy { EditorShortcutTable.action(for: $0) == nil })
    }

    @Test func everyMarkdownKeyChordPlansAnEdit() {
        for shortcut in EditorShortcutTable.all where shortcut.group == .markdown && shortcut.action != .openLink {
            #expect(EditorShortcutTable.edit(for: shortcut.action) != nil)
        }
        for shortcut in EditorShortcutTable.all where shortcut.group != .markdown {
            #expect(EditorShortcutTable.edit(for: shortcut.action) == nil)
        }
    }

    struct Press: Sendable {
        let keyCode: UInt16
        let characters: String
        let flags: NSEvent.ModifierFlags
        let action: EditorShortcutAction

        init(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags, _ action: EditorShortcutAction) {
            (self.keyCode, self.characters, self.flags, self.action) = (keyCode, characters, flags, action)
        }

        static let contract = [
            Press(0x19, "9", [.command, .shift], .taskList), Press(0x12, "¡", [.command, .option], .heading1),
            Press(0x1D, "º", [.command, .option], .paragraph), Press(0x24, "\r", [.command], .toggleCheckbox),
            Press(0x23, "P", [.command, .shift], .toggleViewMode), Press(0x23, "p", [.command], .quickSwitcher),
            Press(0x03, "f", [.command, .option], .replace), Press(0x1D, "0", [.command], .zoomReset),
            Press(0x18, "=", [.command], .zoomIn), Press(0x2D, "n", [.command], .newNote),
            Press(0x1F, "o", [.command], .openFile), Press(0x1F, "O", [.command, .shift], .revealNotesFolder),
            Press(0x01, "s", [.command], .save), Press(0x01, "S", [.command, .shift], .saveAs),
            Press(0x0D, "w", [.command], .closeWindow), Press(0x03, "f", [.command], .find),
            Press(0x13, "™", [.command, .option], .heading2), Press(0x14, "£", [.command, .option], .heading3)
        ]
    }

    @Test(arguments: Press.contract)
    func aKeyEventBecomesItsContractChord(_ press: Press) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: press.flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: press.characters, charactersIgnoringModifiers: press.characters,
                isARepeat: false, keyCode: press.keyCode))

        let chord = try #require(EditorChord(event: event))

        #expect(EditorShortcutTable.action(for: chord) == press.action)
    }

    @Test func aControlChordIsNeverAContractChord() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0, windowNumber: 0,
                context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 0x03))

        #expect(EditorChord(event: event) == nil)
    }
}
