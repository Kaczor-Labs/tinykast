import Foundation
import Testing

@testable import Tinycast

struct TailnetSendPlanTests {
    private static func facts(_ kind: TailnetFileFacts.Kind, size: Int64 = 0, inode: UInt64 = 1) -> TailnetFileFacts {
        TailnetFileFacts(kind: kind, size: size, device: 16, inode: inode)
    }

    private static let disk: [String: TailnetFileFacts] = [
        "/files/a.txt": facts(.regular, size: 10, inode: 1),
        "/files/folder": facts(.directory, inode: 2),
        "/files/link": facts(.link, inode: 3),
        "/files/socket": facts(.other, inode: 4),
        "/files/.hidden": facts(.regular, size: 5, inode: 5)
    ]

    @Test func onlyRegularFilesArePlannedInTheOrderTheyWereSelected() {
        let plan = TailnetSendPlan(
            paths: ["/files/.hidden", "/files/folder", "/files/a.txt", "/files/link", "/files/socket", "/files/gone",
                    "/files/a.txt"],
            lstat: { Self.disk[$0] })

        #expect(plan.items == [
            .init(path: "/files/.hidden", name: "_hidden", size: 5, device: 16, inode: 5),
            .init(path: "/files/a.txt", name: "a.txt", size: 10, device: 16, inode: 1)
        ])
        #expect(plan.skipped == [.folder, .link, .special, .unreadable])
        #expect(plan.totalBytes == 15)
    }

    @Test func twoThousandFilesArePlannedByLstatAlone() {
        let paths = (0..<2_000).map { "/files/\($0).bin" }
        var asked = 0

        let plan = TailnetSendPlan(paths: paths) { _ in
            asked += 1
            return Self.facts(.regular, size: 3, inode: UInt64(asked))
        }

        #expect(plan.items.count == 2_000 && plan.skipped.isEmpty && asked == 2_000)
        #expect(plan.items[1_999].inode == 2_000 && plan.totalBytes == 6_000)
    }

    @Test func anItemMatchesOnlyTheRegularFileThatWasPlanned() {
        let item = TailnetSendPlan.Item(path: "/files/a.txt", name: "a.txt", size: 10, device: 16, inode: 1)

        #expect(item.matches(Self.facts(.regular, size: 99, inode: 1)))
        #expect(!item.matches(Self.facts(.regular, size: 10, inode: 2)))
        #expect(!item.matches(Self.facts(.directory, inode: 1)))
        #expect(!item.matches(TailnetFileFacts(kind: .regular, size: 10, device: 17, inode: 1)))
    }

    @Test func anEmptyPlanSaysWhetherOnlyFoldersWereSelected() {
        let folders = TailnetSendPlan(paths: ["/files/folder"], lstat: { Self.disk[$0] })
        let mixed = TailnetSendPlan(paths: ["/files/folder", "/files/link"], lstat: { Self.disk[$0] })

        #expect(TailnetFailure.emptyPlan(folders) == .foldersUnsupported)
        #expect(TailnetFailure.emptyPlan(mixed) == .nothingToSend)
        #expect(TailnetFailure.emptyPlan(TailnetSendPlan(paths: [], lstat: { _ in nil })) == .nothingToSend)
    }
}

struct TailnetProgressTests {
    private static func phase(
        _ offset: Int64, of size: Int64, _ quiet: TailnetStallWatch.Verdict = .moving
    ) -> TailnetProgress.Phase {
        TailnetProgress.phase(offset: offset, size: size, quiet: quiet, device: "mac-1")
    }

    @Test func thePercentageStopsAtNinetyNineUntilEveryByteWasRead() {
        #expect(Self.phase(0, of: 1_000) == .percent(0))
        #expect(Self.phase(420, of: 1_000) == .percent(42))
        #expect(Self.phase(999, of: 1_000) == .percent(99))
        #expect(Self.phase(999_999, of: 1_000_000) == .percent(99))
        #expect(Self.phase(1_000, of: 1_000) == .finishing)
        #expect(Self.phase(1_200, of: 1_000) == .finishing)
        #expect(Self.phase(0, of: 0) == .finishing)
    }

    @Test func anOffsetThatCouldNotBeReadShowsNoProgressAndDividesNothing() {
        #expect(Self.phase(-1, of: 0) == .finishing)
        #expect(Self.phase(-1, of: 0, .waiting) == .finishing)
        #expect(Self.phase(-1, of: 1_000) == .percent(0))
    }

    @Test func onlyARunningFileTakesClicksForItsCancelButton() {
        let running = TailnetProgress(name: "photo.jpg", position: 1, count: 1, phase: .percent(42))

        #expect(TailnetPillContent.sending(running).takesClicks)
        #expect(!TailnetPillContent.result("Sent", .success).takesClicks)
    }

    @Test func aQuietTransferSaysItWaitsAndAReadFileStillFinishes() {
        #expect(Self.phase(420, of: 1_000, .waiting) == .waiting(device: "mac-1"))
        #expect(Self.phase(1_000, of: 1_000, .waiting) == .finishing)
    }

    @Test func thePillNamesTheFileAndItsPlaceInTheQueue() {
        let alone = TailnetProgress(name: "photo.jpg", position: 1, count: 1, phase: .percent(42))
        let second = TailnetProgress(name: "photo.jpg", position: 2, count: 5, phase: .percent(42))
        let finishing = TailnetProgress(name: "photo.jpg", position: 2, count: 5, phase: .finishing)

        #expect(alone.text == "photo.jpg" && alone.percent == 42)
        #expect(second.text.hasPrefix("photo.jpg · ") && second.text.contains("2") && second.text.contains("5"))
        #expect(finishing.percent == nil && !finishing.text.contains("photo.jpg"))
    }

    @Test func theSummaryCountsWhatWasSentAndWhatWasSkipped() {
        let one = TailnetProgress.summary(sent: 1, skipped: 0, lastName: "a.txt", device: "mac-1")
        let many = TailnetProgress.summary(sent: 3, skipped: 2, lastName: "c.txt", device: "mac-1")
        let none = TailnetProgress.summary(sent: 0, skipped: 2, lastName: "", device: "mac-1")

        #expect(one.tone == .success && one.text.contains("a.txt") && one.text.contains("mac-1"))
        #expect(many.tone == .success && many.text.contains("3") && many.text.contains("2") && !many.text.contains("c.txt"))
        #expect(none.tone == .danger && none.text.contains("2"))
    }

    @Test func aTransferIsStalledOnlyAfterFiveMinutesWithoutAByte() {
        var watch = TailnetStallWatch(now: 0)

        #expect(watch.note(offset: 0, now: 2.9) == .moving)
        #expect(watch.note(offset: 0, now: 3) == .waiting)
        #expect(watch.note(offset: 0, now: 299.9) == .waiting)
        #expect(watch.note(offset: 64, now: 660) == .moving)
        #expect(watch.note(offset: 64, now: 959.9) == .waiting)
        #expect(watch.note(offset: 64, now: 960) == .stalled)
        #expect(watch.note(offset: 65, now: 961) == .moving)
    }
}
