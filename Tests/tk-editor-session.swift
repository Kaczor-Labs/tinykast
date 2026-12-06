import AppKit
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct EditorSessionTests {
    private let rig: EditorModuleRig

    init() throws {
        rig = try EditorModuleRig("editor-session")
    }

    private var files: EditorRig { rig.files }

    private func attributes(of path: String) -> [String] {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = listxattr(path, &buffer, buffer.count, 0)
        guard length > 0 else { return [] }
        return buffer.prefix(length).split(separator: 0).map {
            String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    // MARK: - Opening

    @Test func openingAFileWritesNothingButTheRecentList() async throws {
        let path = try files.write("docs/doc.md", "# Title\n\ntext\n")
        try #require(setxattr(path, "user.test", "1", 1, 0, 0) == 0)
        let before = try EditorRig.identity(path)
        let folder = try EditorRig.identity(files.root + "/docs")
        let names = attributes(of: path)

        let controller = try await rig.open(path)
        await controller.session.quiesce()
        controller.window?.close()

        #expect(try EditorRig.identity(path) == before)
        #expect(try EditorRig.identity(files.root + "/docs") == folder)
        #expect(attributes(of: path) == names)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.root + "/docs") == ["doc.md"])
        #expect(files.recovery.drafts().isEmpty)
        #expect(files.recents.load().items.map(\.path) == [path])
        #expect(files.recents.load().items.first?.kind == .external)
    }

    @Test func aSaveOfACleanBufferWritesNothing() async throws {
        let path = try files.write("doc.md", "text")
        let before = try EditorRig.identity(path)
        let controller = try await rig.open(path)

        #expect(await controller.session.save() == .clean)

        #expect(try EditorRig.identity(path) == before)
    }

    @Test(arguments: EditorBytesTests.corpus.map(\.name))
    func typingACharacterAndDeletingItSavesTheSameBytes(_ name: String) async throws {
        let data = try #require(EditorBytesTests.corpus.first { $0.name == name }).data
        let path = try files.write("doc.md", data)
        let controller = try await rig.open(path)

        rig.type("x", in: controller)
        controller.textView.deleteBackward(nil)

        #expect(controller.session.isDirty)
        #expect(await controller.session.save() == .saved)
        #expect(try files.bytes(path) == data)
    }

    @Test func aMarkdownFileOpensRenderedAndATextFilePlain() async throws {
        let markdown = try await rig.open(try files.write("a.md", "# Title"))
        let text = try await rig.open(try files.write("a.txt", "# Title"))

        #expect(markdown.session.mode == .rendered)
        #expect(markdown.isRendered)
        #expect(text.session.mode == .plain)
        #expect(!text.isRendered)
        #expect(EditorFooter.status(of: markdown.session) == ["UTF-8", "LF", "Rendered"])
        #expect(EditorFooter.status(of: text.session) == ["UTF-8", "LF", "Plain"])
    }

    @Test func aRenderedHeadingHidesItsMarkerOffTheCaretLineAndPlainShowsEveryCharacter() async throws {
        let controller = try await rig.open(try files.write("a.md", "first\n# Title\n"))
        let storage = try #require(controller.textView.textStorage)
        let marker = 6

        #expect((storage.attribute(.font, at: marker, effectiveRange: nil) as? NSFont)?.pointSize == 0.01)

        #expect(controller.route(.toggleViewMode))
        #expect(controller.session.mode == .plain)
        #expect(storage.attribute(.font, at: marker, effectiveRange: nil) as? NSFont == EditorMarkdownTypography.plain)
        #expect(EditorFooter.status(of: controller.session).last == "Plain")
    }

    @Test func togglingTheViewKeepsTheSameTextViewAndItsUndoStack() async throws {
        let controller = try await rig.open(try files.write("a.md", "hello"))
        let view = controller.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        rig.type(" world", in: controller)

        #expect(controller.route(.toggleViewMode))
        #expect(controller.textView === view)
        #expect(view.string == "hello world")
        view.editorUndoManager?.undo()
        #expect(view.string == "hello")

        #expect(controller.route(.toggleViewMode))
        #expect(controller.session.mode == .rendered)
        view.editorUndoManager?.redo()
        #expect(view.string == "hello world")
    }

    // MARK: - Size tiers

    @Test(arguments: [(2_097_152, true), (2_097_153, false)])
    func twoMegabytesIsTheLastSizeThatRenders(_ size: Int, _ renders: Bool) async throws {
        let line = "Some prose that fills a line of the file.\n"
        var text = String(repeating: line, count: size / line.utf8.count)
        text += String(repeating: "x", count: size - text.utf8.count)
        let controller = try await rig.open(try files.write("big.md", text))

        #expect((controller.textView is EditorRichTextView) == renders)
        #expect((controller.textView is EditorPlainTextView) == !renders)
        #expect((controller.textView.textLayoutManager != nil) == renders)
        #expect(controller.session.mode == (renders ? .rendered : .plain))
        #expect(controller.session.canToggleMode == renders)
        #expect(controller.session.banner == (renders ? nil : .largeFile))
        #expect(EditorFooter.status(of: controller.session).last == (renders ? "Rendered" : "Large file — Plain"))

        controller.session.toggleMode()
        #expect(controller.session.mode == .plain)
    }

    @Test func aFileOverTwentyMegabytesIsRefusedWithAMessageAndNoWindow() async throws {
        let path = files.root + "/huge.txt"
        FileManager.default.createFile(atPath: path, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.truncate(atOffset: 20_971_521)
        try handle.close()

        #expect(await rig.module.open(path) == nil)

        #expect(rig.answers.messages == ["Too large to open (over 20 MB)"])
        #expect(rig.module.controllers.isEmpty)
    }

    @Test func aBinaryFileIsRefusedWithNoWindow() async throws {
        let path = try files.write("image.md", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]))

        #expect(await rig.module.open(path) == nil)

        #expect(rig.answers.messages == ["Not a text file"])
        #expect(rig.module.controllers.isEmpty)
    }

    // MARK: - Read-only and mixed endings

    @Test func aFileThatIsNotUTF8IsReadOnlyAndOffersSaveAs() async throws {
        let original = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])
        let path = try files.write("latin.txt", original)
        let controller = try await rig.open(path)
        let shown = controller.textView.string

        rig.type("x", in: controller)

        #expect(!controller.textView.isEditable)
        #expect(controller.textView.string == shown)
        #expect(controller.session.banner == .readOnly)
        #expect(EditorFooter.status(of: controller.session) == ["Read-only", "Plain"])
        #expect(await controller.session.save() == .blocked)
        #expect(try files.bytes(path) == original)

        rig.answers.savePath = files.root + "/copy.txt"
        await controller.save()
        #expect(controller.session.path == files.root + "/copy.txt")
        #expect(controller.textView.isEditable)
        #expect(try files.bytes(path) == original)
    }

    @Test func aFileWithoutWritePermissionIsReadOnlyAndKeepsItsMode() async throws {
        let path = try files.write("locked.md", "text")
        try #require(chmod(path, 0o444) == 0)
        let controller = try await rig.open(path)

        #expect(controller.session.banner == .readOnly)
        #expect(!controller.textView.isEditable)
        #expect(EditorFooter.status(of: controller.session) == ["UTF-8", "LF", "Read-only", "Rendered"])
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o444)
    }

    @Test func theFirstSaveOfAMixedFileAsksAndCancelWritesNothing() async throws {
        let original = Data("a\r\nb\r\nc\n".utf8)
        let path = try files.write("mixed.txt", original)
        let controller = try await rig.open(path)
        #expect(EditorFooter.status(of: controller.session) == ["UTF-8", "Mixed", "Plain"])
        rig.type("x", in: controller)

        rig.answers.choice = nil
        #expect(await controller.session.save() == .cancelled)
        #expect(try files.bytes(path) == original)
        #expect(rig.answers.questions == ["Normalize line endings to CRLF?"])

        rig.answers.choice = 0
        #expect(await controller.session.save() == .saved)
        #expect(try files.bytes(path) == Data("xa\r\nb\r\nc\r\n".utf8))

        rig.type("y", in: controller)
        #expect(await controller.session.save() == .saved)
        #expect(rig.answers.questions.count == 2)
    }

    // MARK: - Closing, quitting and coming back

    @Test func closingADirtyExternalFileAsksAndSaveWritesItFirst() async throws {
        let path = try files.write("doc.md", "one")
        let controller = try await rig.open(path)
        rig.type("x", in: controller)
        #expect(controller.window?.isDocumentEdited == true)

        rig.answers.choice = 0
        await controller.confirmClose()

        #expect(rig.answers.questions.contains("Save changes to “doc.md”?"))
        #expect(try files.bytes(path) == Data("xone".utf8))
        #expect(controller.window == nil)
        #expect(rig.module.controllers.isEmpty)
        #expect(files.recovery.drafts().isEmpty)
    }

    @Test func dontSaveClosesAndLeavesNeitherAChangeNorADraft() async throws {
        let path = try files.write("doc.md", "one")
        let controller = try await rig.open(path)
        rig.type("x", in: controller)
        await controller.session.quiesce()
        #expect(files.recovery.drafts().count == 1)

        rig.answers.choice = 1
        await controller.confirmClose()

        #expect(controller.window == nil)
        #expect(try files.bytes(path) == Data("one".utf8))
        #expect(files.recovery.drafts().isEmpty)
    }

    @Test func cancelKeepsTheWindowOpenAndDirty() async throws {
        let controller = try await rig.open(try files.write("doc.md", "one"))
        let window = try #require(controller.window)
        rig.type("x", in: controller)

        rig.answers.choice = nil
        #expect(!controller.windowShouldClose(window))
        await controller.confirmClose()

        #expect(controller.window != nil)
        #expect(controller.session.isDirty)
    }

    @Test func closingADirtyNoteSavesItWithoutAsking() async throws {
        let path = try files.write("Notes/a.md", "one")
        let controller = try await rig.open(path)
        #expect(controller.session.kind == .note)
        controller.textView.insertText("x", replacementRange: NSRange(location: 0, length: 0))

        await controller.confirmClose()

        #expect(rig.answers.questions.isEmpty)
        #expect(controller.window == nil)
        #expect(try files.bytes(path) == Data("xone".utf8))
    }

    @Test func closingANoteThatChangedOnDiskKeepsItsWindowAndItsText() async throws {
        let path = try files.write("Notes/a.md", "one")
        let controller = try await rig.open(path)
        try files.replace(path, with: "theirs")
        rig.type("x", in: controller)

        await controller.confirmClose()

        #expect(controller.window != nil)
        #expect(controller.session.banner == .changed)
        #expect(controller.session.isDirty)
        #expect(try files.bytes(path) == Data("theirs".utf8))
    }

    @Test func aDraftOverAFileThatCannotBeReadNeverOverwritesIt() async throws {
        let binary = Data([0x61, 0x00, 0x62])
        let path = try files.write("doc.md", binary)
        let draft = EditorDraft(
            path: path, kind: .external, baselineDigest: EditorBaseline.digest(of: Data("one".utf8)),
            text: "draft", savedAt: Date(timeIntervalSince1970: 1))
        let session = EditorSession(draft: draft, loaded: nil, fileIsGone: false, environment: files.environment)
        session.host = EditorRig.Host("draft")

        #expect(session.banner == .changed)
        #expect(await session.save() == .blocked)
        #expect(try files.bytes(path) == binary)
    }

    @Test func aDraftWhoseFileIsOpenedMeanwhileDoesNotStopTheOthersComingBack() async throws {
        let first = try files.write("a.md", String(repeating: "a line of text\n", count: 100_000))
        let second = try files.write("b.md", "two")
        for (index, path) in [first, second].enumerated() {
            files.recovery.write(
                EditorDraft(
                    path: path, kind: .external, baselineDigest: nil, text: "draft",
                    savedAt: Date(timeIntervalSince1970: TimeInterval(index))))
        }

        rig.relaunch()
        _ = try await rig.open(first)
        await rig.module.quiesce()

        #expect(rig.module.controllers.compactMap(\.session.path).sorted() == [first, second])
    }

    @Test func saveAsThroughALinkedFolderEditsTheRealFileAndBecomesMarkdown() async throws {
        let controller = try await rig.open(try files.write("a.txt", "# one"))
        try FileManager.default.createDirectory(atPath: files.root + "/real", withIntermediateDirectories: true)
        try #require(symlink("real", files.root + "/alias") == 0)
        #expect(!controller.isMarkdownDocument)

        #expect(await controller.session.saveAs(files.root + "/alias/b.md"))

        #expect(controller.session.path == files.root + "/real/b.md")
        #expect(controller.isMarkdownDocument)
        #expect(try files.bytes(files.root + "/real/b.md") == Data("# one".utf8))
    }

    @Test func aQuitLeavesADraftAndTheNextStartReopensItDirtyWithoutTouchingTheFile() async throws {
        let path = try files.write("doc.md", "one")
        let controller = try await rig.open(path)
        rig.type("unsaved ", in: controller)

        await rig.module.prepareForTermination()

        #expect(rig.answers.questions.isEmpty)
        let draft = try #require(files.recovery.drafts().first)
        #expect(draft.path == path)
        #expect(draft.kind == .external)
        #expect(draft.text == "unsaved one")
        #expect(draft.baselineDigest == EditorBaseline.digest(of: Data("one".utf8)))
        #expect(try files.bytes(path) == Data("one".utf8))

        rig.relaunch()
        await rig.module.quiesce()

        let restored = try #require(rig.module.controllers.first)
        #expect(rig.module.controllers.count == 1)
        #expect(restored.textView.string == "unsaved one")
        #expect(restored.session.isDirty)
        #expect(restored.session.isRecovered)
        #expect(restored.session.banner == nil)
        #expect(try files.bytes(path) == Data("one".utf8))

        #expect(await restored.session.save() == .saved)
        #expect(try files.bytes(path) == Data("unsaved one".utf8))
        #expect(files.recovery.drafts().isEmpty)
    }

    @Test func aRecoveredNoteIsNeverAutosavedOverItsFile() async throws {
        let path = try files.write("Notes/a.md", "one")
        let controller = try await rig.open(path)
        rig.type("more ", in: controller)
        controller.window?.close()
        #expect(try files.bytes(path) == Data("one".utf8))

        rig.relaunch()
        await rig.module.quiesce()
        let restored = try #require(rig.module.controllers.first)
        rig.type("and more ", in: restored)
        await restored.session.quiesce()

        #expect(restored.session.kind == .note)
        #expect(restored.session.isAutosavePaused)
        #expect(try files.bytes(path) == Data("one".utf8))
    }

    @Test func aDraftWhoseFileChangedSinceShowsTheChangedBannerAtOnce() async throws {
        let path = try files.write("doc.md", "one")
        let controller = try await rig.open(path)
        rig.type("mine ", in: controller)
        controller.window?.close()
        try files.write("doc.md", "theirs")

        rig.relaunch()
        await rig.module.quiesce()

        let restored = try #require(rig.module.controllers.first)
        #expect(restored.session.banner == .changed)
        #expect(restored.textView.string == "mine one")
        #expect(try files.bytes(path) == Data("theirs".utf8))
    }

    @Test func aWindowClosedWithoutAskingKeepsItsTextAsADraft() async throws {
        let path = try files.write("doc.md", "one")
        let controller = try await rig.open(path)
        rig.type("x", in: controller)

        controller.window?.close()

        #expect(files.recovery.drafts().map(\.text) == ["xone"])
        #expect(try files.bytes(path) == Data("one".utf8))
        #expect(rig.module.controllers.isEmpty)
    }

    @Test func draftsAreReadableByTheUserAlone() async throws {
        let controller = try await rig.open(try files.write("doc.md", "one"))
        rig.type("x", in: controller)
        controller.session.writeDraftNow()

        let folder = files.recovery.directory.path
        let file = try #require(try FileManager.default.contentsOfDirectory(atPath: folder).first)
        let attributes = try FileManager.default.attributesOfItem(atPath: folder + "/" + file)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int == 0o700)
    }

    @Test func afterTheLastWindowClosesNothingIsWatchedAndNoDescriptorIsLeft() async throws {
        let paths = [
            try files.write("a/one.md", "1"), try files.write("a/two.txt", "2"), try files.write("b/three.md", "3")
        ]
        for path in paths { _ = try await rig.open(path) }
        await rig.module.quiesce()

        #expect(rig.module.watchedSourceCount == 5)
        #expect(files.openDescriptors() == 5)

        for controller in rig.module.controllers { controller.window?.close() }
        await files.drain()

        #expect(rig.module.controllers.isEmpty)
        #expect(rig.module.watchedSourceCount == 0)
        #expect(files.openDescriptors() == 0)
    }

    // MARK: - Notes, windows and the module

    @Test func aNewNoteHasAWindowAndNoFileUntilItsFirstCharacter() async throws {
        let controller = rig.module.newNote()
        #expect(controller.window?.title == "Untitled.md")
        #expect(!FileManager.default.fileExists(atPath: files.notesPath))

        rig.type("a", in: controller)
        await controller.session.quiesce()

        #expect(try files.bytes(files.notesPath + "/Untitled.md") == Data("a".utf8))
        #expect(controller.window?.isDocumentEdited == false)
        #expect(files.recents.load().items.first?.kind == .note)
    }

    @Test func twoWindowsWithOneNameShowTheirFolders() async throws {
        let first = try await rig.open(try files.write("a/doc.md", "1"))
        let second = try await rig.open(try files.write("b/doc.md", "2"))
        let other = try await rig.open(try files.write("b/other.md", "3"))

        #expect(first.window?.title == "doc.md — a")
        #expect(second.window?.title == "doc.md — b")
        #expect(other.window?.title == "other.md")

        second.window?.close()
        #expect(first.window?.title == "doc.md")
    }

    @Test func theSwitcherListsOpenWindowsThenNotesThenRecentFiles() async throws {
        let note = try files.write("Notes/idea.md", "n")
        let recent = try files.write("old.txt", "r")
        let open = try files.write("open.md", "o")
        try await rig.open(recent).window?.close()
        _ = try await rig.open(open)

        let items = rig.module.switcherItems(recentOnly: false)

        #expect(items.map(\.path) == [open, note, recent])
        #expect(items.map(\.source) == [.window, .note, .recent])
        #expect(rig.module.switcherItems(recentOnly: true).map(\.path) == [open, recent])
        #expect(EditorSwitcherList.filter(items, query: "id").map(\.path) == [note])
        #expect(EditorSwitcherList.filter(items, query: "o").map(\.path) == [open, recent])
    }

    @Test(.timeLimit(.minutes(1)))
    func aReloadKeepsTheCaretOnItsLineAndColumn() async throws {
        let path = try files.write("doc.md", "first\nsecond\nthird\n")
        let controller = try await rig.open(path)
        controller.textView.setSelectedRange(NSRange(location: 9, length: 0))

        try files.replace(path, with: "a much longer first line\nsecond\nthird\n")
        await files.until { controller.session.stats.characters == 35 }

        #expect(controller.textView.selectedRange() == NSRange(location: 28, length: 0))
        #expect(controller.textView.editorUndoManager?.canUndo == false)
    }

    // MARK: - Markdown commands

    @Test func aMarkdownCommandEditsTheSourceInBothViewsOfAMarkdownFile() async throws {
        let controller = try await rig.open(try files.write("a.md", "hello"))
        let view = try #require(controller.textView as? EditorRichTextView)
        view.setSelectedRange(NSRange(location: 0, length: 5))

        #expect(view.perform(.toggleInline(.bold)))
        #expect(view.string == "**hello**")

        controller.session.toggleMode()
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(view.perform(.setHeading(level: 2)))
        #expect(view.string == "## **hello**")
    }

    @Test func aTextFileIgnoresEveryMarkdownCommand() async throws {
        let controller = try await rig.open(try files.write("a.txt", "- [ ] hello"))
        let view = try #require(controller.textView as? EditorRichTextView)
        view.setSelectedRange(NSRange(location: 0, length: 11))

        for shortcut in EditorShortcutTable.all {
            guard let edit = EditorShortcutTable.edit(for: shortcut.action) else { continue }
            #expect(!view.perform(edit))
        }
        view.insertTab(nil)

        #expect(view.string == "\t")
        #expect(!controller.isMarkdownDocument)
    }

    @Test func commandEnterTogglesTheCheckboxUnderTheCaret() async throws {
        let controller = try await rig.open(try files.write("a.md", "- [ ] buy milk\n"))
        let view = try #require(controller.textView as? EditorRichTextView)
        view.setSelectedRange(NSRange(location: 8, length: 0))

        #expect(view.perform(.toggleTaskState))
        #expect(view.string == "- [x] buy milk\n")
        #expect(view.perform(.toggleTaskState))
        #expect(view.string == "- [ ] buy milk\n")
    }

    @Test func theWindowCarriesOutEveryFileAndViewChordAndLeavesTheRestToTheTextView() async throws {
        let controller = try await rig.open(try files.write("a.md", "text"))
        let handled: [EditorShortcutAction] = [
            .newNote, .openFile, .revealNotesFolder, .save, .saveAs, .toggleViewMode, .zoomIn, .zoomOut, .zoomReset
        ]

        for action in handled { #expect(controller.route(action), "\(action)") }
        for shortcut in EditorShortcutTable.all where shortcut.group == .markdown || shortcut.group == .reserved {
            #expect(!controller.route(shortcut.action), "\(shortcut.action)")
        }
        for action in [EditorShortcutAction.undo, .redo, .dismiss] { #expect(!controller.route(action)) }

        #expect(rig.answers.opened == [URL(fileURLWithPath: files.notesPath, isDirectory: true)])
        #expect(rig.module.controllers.count == 2)
        #expect(EditorMarkdownTypography.bodySize == EditorMarkdownTypography.defaultBodySize)
    }

    // MARK: - The Notes switch

    @Test func withNotesOffAFileInTheNotesFolderIsAnOrdinaryFile() async throws {
        rig.context.switchStore.set(EditorAddon.notesSwitchID, on: false)
        let path = try files.write("Notes/a.md", "one")
        let controller = try await rig.open(path)

        rig.type("x", in: controller)
        await controller.session.quiesce()

        #expect(controller.session.kind == .external)
        #expect(controller.session.isDirty)
        #expect(try files.bytes(path) == Data("one".utf8))
        #expect(rig.module.switcherItems(recentOnly: false).map { $0.source } == [.window])
        #expect(controller.route(.newNote) && controller.route(.revealNotesFolder))
        #expect(rig.answers.messages == ["Notes are off", "Notes are off"])
        #expect(rig.module.controllers.count == 1 && rig.answers.opened.isEmpty)
    }

    @Test func turningNotesOffUnderAnOpenNoteStopsItsAutosave() async throws {
        let path = try files.write("Notes/a.md", "one")
        let controller = try await rig.open(path)
        #expect(controller.session.kind == .note)

        rig.context.switchStore.set(EditorAddon.notesSwitchID, on: false)
        rig.type("x", in: controller)
        await controller.session.quiesce()

        #expect(controller.session.kind == .external)
        #expect(controller.session.isDirty)
        #expect(try files.bytes(path) == Data("one".utf8))
    }
}
