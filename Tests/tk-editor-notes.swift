import Foundation
import Testing

@testable import Tinycast

@MainActor
struct EditorNotesTests {
    private let rig: EditorRig

    init() throws {
        rig = try EditorRig("editor-notes")
    }

    private func newNote() -> (session: EditorSession, host: EditorRig.Host) {
        let folder = EditorNotesFolder(configured: rig.notesPath, home: "/nonexistent")
        let session = EditorSession(newNoteNamed: folder.nextName(), environment: rig.environment)
        let host = EditorRig.Host()
        session.host = host
        session.start()
        return (session, host)
    }

    private func notes() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: rig.notesPath)) ?? []).sorted()
    }

    @Test(arguments: [
        ([String](), 1), (["Untitled.md"], 2), (["untitled.MD", "Untitled 2.md"], 3), (["Untitled 2.md"], 1),
        (["Untitled.md", "Untitled 3.md"], 2), (["Untitled.txt"], 1)
    ])
    func aNewNoteTakesTheLowestFreeNumber(_ existing: [String], _ number: Int) {
        #expect(EditorNoteNaming.lowestFree(among: existing) == number)
    }

    @Test func theFirstNoteIsUntitledAndLaterOnesAreNumbered() {
        #expect(EditorNoteNaming.name(1) == "Untitled.md")
        #expect(EditorNoteNaming.name(2) == "Untitled 2.md")
    }

    @Test func theNotesFolderDefaultsToNotesInTheHomeFolder() {
        #expect(EditorNotesFolder(configured: nil, home: "/root-of-home").path == "/root-of-home/Notes")
        #expect(EditorNotesFolder(configured: "", home: "/root-of-home").path == "/root-of-home/Notes")
        #expect(EditorNotesFolder(configured: "/elsewhere", home: "/root-of-home").path == "/elsewhere")
    }

    @Test func onlyAMarkdownFileDirectlyInsideTheNotesFolderIsANote() {
        #expect(EditorDocumentKind.kind(ofPath: "/n/a.md", notesFolder: "/n") == .note)
        #expect(EditorDocumentKind.kind(ofPath: "/n/sub/a.md", notesFolder: "/n") == .external)
        #expect(EditorDocumentKind.kind(ofPath: "/n/a.txt", notesFolder: "/n") == .external)
        #expect(EditorDocumentKind.kind(ofPath: "/other/a.md", notesFolder: "/n") == .external)
    }

    @Test func anUntouchedNewNoteLeavesNothingOnDisk() async {
        let note = newNote()

        note.host.text = "  \n\t"
        note.session.textDidChange()
        await note.session.quiesce()
        note.session.writeDraftNow()
        note.session.close()

        #expect(!FileManager.default.fileExists(atPath: rig.notesPath))
        #expect(rig.recovery.drafts().isEmpty)
        #expect(note.session.path == nil)
        #expect(!note.session.isDirty)
    }

    @Test func theFirstCharacterCreatesTheFileAndAutosaveFillsIt() async throws {
        let note = newNote()

        rig.type("a", into: note)
        #expect(notes() == ["Untitled.md"])
        await note.session.quiesce()

        let path = try #require(note.session.path)
        #expect(path == rig.notesPath + "/Untitled.md")
        #expect(try rig.bytes(path) == Data("a".utf8))
        #expect(!note.session.isDirty)
        #expect(note.session.kind == .note)
    }

    @Test func theNextNoteIsNumberedAndANameTakenMeanwhileIsSkipped() async throws {
        let first = newNote()
        rig.type("a", into: first)
        let second = newNote()
        let third = newNote()
        try rig.write("Notes/Untitled 2.md", "someone else's")

        rig.type("b", into: second)
        rig.type("c", into: third)
        await first.session.quiesce()
        await second.session.quiesce()
        await third.session.quiesce()

        #expect(notes() == ["Untitled 2.md", "Untitled 3.md", "Untitled 4.md", "Untitled.md"])
        #expect(try rig.bytes(rig.notesPath + "/Untitled 2.md") == Data("someone else's".utf8))
        #expect(try rig.bytes(rig.notesPath + "/Untitled 3.md") == Data("b".utf8))
    }

    @Test func aNoteAutosavesThreeHundredMillisecondsAfterTypingStops() async throws {
        let timed = try EditorRig("editor-notes-timed", passesTime: false)
        let path = try timed.write("Notes/a.md", "one")
        let pair = try await timed.session(path)
        var waits = timed.waits.waits.makeAsyncIterator()

        timed.type(" two", into: pair)
        var autosave: ControlledWaits.Wait?
        while autosave == nil, let wait = await waits.next() {
            if wait.duration == .milliseconds(300) { autosave = wait }
        }
        #expect(try timed.bytes(path) == Data("one".utf8))

        timed.waits.releaseAll()
        await pair.session.quiesce()
        #expect(try timed.bytes(path) == Data("one two".utf8))
    }

    @Test func anExternalFileIsNeverAutosaved() async throws {
        let path = try rig.write("docs/a.md", "one")
        let pair = try await rig.session(path)

        rig.type(" two", into: pair)
        await pair.session.quiesce()

        #expect(pair.session.kind == .external)
        #expect(pair.session.isDirty)
        #expect(try rig.bytes(path) == Data("one".utf8))
        #expect(await pair.session.save() == .saved)
        #expect(try rig.bytes(path) == Data("one two".utf8))
    }

    @Test func autosaveStopsAtTheChangedBannerAndWritesNothingOverTheOtherEdit() async throws {
        let path = try rig.write("Notes/a.md", "one")
        let pair = try await rig.session(path)
        try rig.replace(path, with: "theirs")

        rig.type(" mine", into: pair)
        await pair.session.quiesce()

        #expect(pair.session.banner == .changed)
        #expect(pair.session.isAutosavePaused)
        #expect(pair.host.text == "one mine")
        #expect(try rig.bytes(path) == Data("theirs".utf8))
    }

    @Test func aDeletedNoteIsNeverCreatedAgain() async throws {
        let path = try rig.write("Notes/a.md", "one")
        let pair = try await rig.session(path)
        try FileManager.default.removeItem(atPath: path)

        rig.type(" more", into: pair)
        await pair.session.quiesce()
        #expect(pair.session.banner == .deleted)

        rig.type(" and more", into: pair)
        await pair.session.quiesce()
        #expect(await pair.session.save() == .blocked)
        #expect(!FileManager.default.fileExists(atPath: path))
        #expect(rig.recovery.drafts().map(\.text) == ["one more and more"])
    }

    @Test func saveAsMovesTheWindowToAnExternalFileAndLeavesTheNoteAsItWas() async throws {
        let path = try rig.write("Notes/a.md", "one")
        let pair = try await rig.session(path)
        let target = rig.root + "/copy.md"
        pair.host.text = "one two"

        #expect(await pair.session.saveAs(target))

        #expect(pair.session.path == target)
        #expect(pair.session.kind == .external)
        #expect(!pair.session.isDirty)
        #expect(try rig.bytes(target) == Data("one two".utf8))
        #expect(try rig.bytes(path) == Data("one".utf8))
    }

    @Test func theNotesListHoldsMarkdownFilesDirectlyInsideNewestFirst() throws {
        let old = try rig.write("Notes/old.md", "")
        let new = try rig.write("Notes/new.md", "")
        try rig.write("Notes/skip.txt", "")
        try rig.write("Notes/sub/deep.md", "")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: old)

        #expect(EditorNotesFolder(configured: rig.notesPath, home: "/nonexistent").notes() == [new, old])
    }
}
