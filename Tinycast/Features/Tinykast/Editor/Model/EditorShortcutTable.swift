import Foundation

/// A key press in contract terms: `mod` is Command on macOS and Control on Linux.
struct EditorChord: Sendable, Hashable {
    struct Modifiers: OptionSet, Sendable, Hashable {
        let rawValue: Int
        static let mod = Modifiers(rawValue: 1)
        static let shift = Modifiers(rawValue: 2)
        static let alt = Modifiers(rawValue: 4)
    }

    enum Key: Sendable, Hashable {
        case character(Character)
        /// The physical digit key, since a shifted or optioned digit types a different character.
        case digit(Int)
        case enter
        case tab
        case escape
        case click
    }

    var modifiers: Modifiers
    var key: Key

    init(_ modifiers: Modifiers, _ key: Key) {
        self.modifiers = modifiers
        self.key = key
    }
}

enum EditorShortcutAction: Sendable, Hashable, CaseIterable {
    case newNote, openFile, revealNotesFolder, quickSwitcher, save, saveAs, closeWindow
    case toggleViewMode, zoomIn, zoomOut, zoomReset, find, findNext, findPrevious, replace, dismiss, undo, redo
    case bold, italic, inlineCode, link, strikethrough, heading1, heading2, heading3, paragraph
    case orderedList, bulletList, taskList, blockquote, codeBlock, toggleCheckbox, indent, outdent, openLink
    case goToLine, copyAsHTML, shortcutSheet, reopenClosedWindow
}

struct EditorShortcut: Sendable, Equatable {
    enum Group: Sendable, Equatable { case files, view, markdown, reserved }

    let action: EditorShortcutAction
    let group: Group
    let chord: EditorChord
    /// Extra chords Linux keeps from the editor it forks; macOS has none.
    var linuxAliases: [EditorChord] = []
}

/// The one keybinding table both platforms implement; a chord means one thing everywhere.
enum EditorShortcutTable {
    enum Platform: Sendable, CaseIterable { case macOS, linux }

    static let all: [EditorShortcut] = files + view + markdown + reserved

    private static let files: [EditorShortcut] = [
        .init(action: .newNote, group: .files, chord: .init(.mod, .character("n"))),
        .init(action: .openFile, group: .files, chord: .init(.mod, .character("o"))),
        .init(action: .revealNotesFolder, group: .files, chord: .init([.mod, .shift], .character("o"))),
        .init(action: .quickSwitcher, group: .files, chord: .init(.mod, .character("p"))),
        .init(action: .save, group: .files, chord: .init(.mod, .character("s"))),
        .init(action: .saveAs, group: .files, chord: .init([.mod, .shift], .character("s"))),
        .init(action: .closeWindow, group: .files, chord: .init(.mod, .character("w")))
    ]

    private static let view: [EditorShortcut] = [
        .init(action: .toggleViewMode, group: .view, chord: .init([.mod, .shift], .character("p"))),
        .init(action: .zoomIn, group: .view, chord: .init(.mod, .character("="))),
        .init(action: .zoomOut, group: .view, chord: .init(.mod, .character("-"))),
        .init(action: .zoomReset, group: .view, chord: .init(.mod, .digit(0))),
        .init(action: .find, group: .view, chord: .init(.mod, .character("f"))),
        .init(action: .findNext, group: .view, chord: .init(.mod, .character("g"))),
        .init(action: .findPrevious, group: .view, chord: .init([.mod, .shift], .character("g"))),
        .init(
            action: .replace, group: .view, chord: .init([.mod, .alt], .character("f")),
            linuxAliases: [.init(.mod, .character("h"))]),
        .init(action: .dismiss, group: .view, chord: .init([], .escape)),
        .init(action: .undo, group: .view, chord: .init(.mod, .character("z"))),
        .init(
            action: .redo, group: .view, chord: .init([.mod, .shift], .character("z")),
            linuxAliases: [.init(.mod, .character("y"))])
    ]

    private static let markdown: [EditorShortcut] = [
        .init(action: .bold, group: .markdown, chord: .init(.mod, .character("b"))),
        .init(action: .italic, group: .markdown, chord: .init(.mod, .character("i"))),
        .init(action: .inlineCode, group: .markdown, chord: .init(.mod, .character("e"))),
        .init(action: .link, group: .markdown, chord: .init(.mod, .character("k"))),
        .init(action: .strikethrough, group: .markdown, chord: .init([.mod, .shift], .character("x"))),
        .init(action: .heading1, group: .markdown, chord: .init([.mod, .alt], .digit(1))),
        .init(action: .heading2, group: .markdown, chord: .init([.mod, .alt], .digit(2))),
        .init(action: .heading3, group: .markdown, chord: .init([.mod, .alt], .digit(3))),
        .init(action: .paragraph, group: .markdown, chord: .init([.mod, .alt], .digit(0))),
        .init(action: .orderedList, group: .markdown, chord: .init([.mod, .shift], .digit(7))),
        .init(action: .bulletList, group: .markdown, chord: .init([.mod, .shift], .digit(8))),
        .init(action: .taskList, group: .markdown, chord: .init([.mod, .shift], .digit(9))),
        .init(action: .blockquote, group: .markdown, chord: .init([.mod, .shift], .character("b"))),
        .init(action: .codeBlock, group: .markdown, chord: .init([.mod, .alt], .character("c"))),
        .init(action: .toggleCheckbox, group: .markdown, chord: .init(.mod, .enter)),
        .init(action: .indent, group: .markdown, chord: .init([], .tab)),
        .init(action: .outdent, group: .markdown, chord: .init(.shift, .tab)),
        .init(action: .openLink, group: .markdown, chord: .init(.mod, .click))
    ]

    /// Held back for later features, so nothing else may take them on either platform.
    private static let reserved: [EditorShortcut] = [
        .init(action: .goToLine, group: .reserved, chord: .init(.mod, .character("l"))),
        .init(action: .copyAsHTML, group: .reserved, chord: .init([.mod, .shift], .character("c"))),
        .init(action: .shortcutSheet, group: .reserved, chord: .init(.mod, .character("/"))),
        .init(action: .reopenClosedWindow, group: .reserved, chord: .init([.mod, .shift], .character("t")))
    ]

    static func chords(of shortcut: EditorShortcut, on platform: Platform) -> [EditorChord] {
        platform == .linux ? [shortcut.chord] + shortcut.linuxAliases : [shortcut.chord]
    }

    /// What a chord does on macOS; a reserved chord does nothing yet.
    static func action(for chord: EditorChord) -> EditorShortcutAction? {
        all.first { $0.chord == chord && $0.group != .reserved }?.action
    }

    static func group(of action: EditorShortcutAction) -> EditorShortcut.Group? {
        all.first { $0.action == action }?.group
    }

    /// The edit a Markdown action plans; nil for actions the window or the pointer carries out.
    static func edit(for action: EditorShortcutAction) -> EditorEditAction? {
        switch action {
        case .bold: .toggleInline(.bold)
        case .italic: .toggleInline(.italic)
        case .inlineCode: .toggleInline(.code)
        case .strikethrough: .toggleInline(.strikethrough)
        case .link: .toggleLink
        case .heading1: .setHeading(level: 1)
        case .heading2: .setHeading(level: 2)
        case .heading3: .setHeading(level: 3)
        case .paragraph: .setHeading(level: 0)
        case .orderedList: .toggleList(.ordered)
        case .bulletList: .toggleList(.bullet)
        case .taskList: .toggleList(.task)
        case .blockquote: .toggleQuote
        case .codeBlock: .toggleCodeBlock
        case .toggleCheckbox: .toggleTaskState
        case .indent: .indent
        case .outdent: .outdent
        default: nil
        }
    }
}
