import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct EditorShortcutTests {
    @Test(arguments: EditorShortcutTable.Platform.allCases)
    func noChordMeansTwoThingsOnAPlatform(_ platform: EditorShortcutTable.Platform) {
        let chords = EditorShortcutTable.all.flatMap { EditorShortcutTable.chords(of: $0, on: platform) }

        #expect(Set(chords).count == chords.count)
    }

    @Test func everyActionHasExactlyOneRow() {
        let actions = EditorShortcutTable.all.map(\.action)

        #expect(Set(actions).count == actions.count)
        #expect(Set(actions) == Set(EditorShortcutAction.allCases))
    }

    @Test func everyContractChordRoutesToItsActionAndAReservedOneToNothing() {
        for shortcut in EditorShortcutTable.all {
            let routed = EditorShortcutTable.action(for: shortcut.chord)
            #expect(routed == (shortcut.group == .reserved ? nil : shortcut.action))
        }
    }

    @Test func theContractChordsAreTheOnesTheTwoPlatformsAgreedOn() {
        let table = Dictionary(uniqueKeysWithValues: EditorShortcutTable.all.map { ($0.action, $0.chord) })

        #expect(table[.toggleViewMode] == EditorChord([.mod, .shift], .character("p")))
        #expect(table[.newNote] == EditorChord(.mod, .character("n")))
        #expect(table[.openFile] == EditorChord(.mod, .character("o")))
        #expect(table[.revealNotesFolder] == EditorChord([.mod, .shift], .character("o")))
        #expect(table[.save] == EditorChord(.mod, .character("s")))
        #expect(table[.saveAs] == EditorChord([.mod, .shift], .character("s")))
        #expect(table[.closeWindow] == EditorChord(.mod, .character("w")))
        #expect(table[.find] == EditorChord(.mod, .character("f")))
        #expect(table[.replace] == EditorChord([.mod, .alt], .character("f")))
        #expect(table[.quickSwitcher] == EditorChord(.mod, .character("p")))
        #expect(table[.taskList] == EditorChord([.mod, .shift], .digit(9)))
        #expect(table[.toggleCheckbox] == EditorChord(.mod, .enter))
        #expect(table[.heading1] == EditorChord([.mod, .alt], .digit(1)))
        #expect(table[.heading2] == EditorChord([.mod, .alt], .digit(2)))
        #expect(table[.heading3] == EditorChord([.mod, .alt], .digit(3)))
        #expect(table[.paragraph] == EditorChord([.mod, .alt], .digit(0)))
    }

    @Test func linuxKeepsItsTwoAliasesAndMacOSHasNone() {
        let replace = EditorShortcutTable.all.first { $0.action == .replace }
        let redo = EditorShortcutTable.all.first { $0.action == .redo }

        #expect(replace?.linuxAliases == [EditorChord(.mod, .character("h"))])
        #expect(redo?.linuxAliases == [EditorChord(.mod, .character("y"))])
        #expect(EditorShortcutTable.all.allSatisfy { EditorShortcutTable.chords(of: $0, on: .macOS) == [$0.chord] })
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
            Press(0x18, "=", [.command], .zoomIn)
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
