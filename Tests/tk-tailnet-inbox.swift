import Foundation
import Testing

@testable import Tinycast

@Suite(.timeLimit(.minutes(1)))
struct TailnetInboxTests {
    private static func answer(_ body: String, _ status: Int) -> Data { Data("\(body)\n\(status)".utf8) }

    private static let words: Set = [
        "waiting", "inert", "notRunning", "unavailable", "paused", "permission", "noSpace", "failing", "folder"
    ]

    private static let two = #"[{"Name":"report.pdf","Size":1200},{"Name":"notes.txt","Size":5}]"# + "\n"

    @Test func theWaiterOutcomeTableHasEveryRow() {
        let files = [TailnetInboxFile(name: "report.pdf", size: 1_200), TailnetInboxFile(name: "notes.txt", size: 5)]
        #expect(TailnetInbox.outcome(exit: 0, output: Self.answer(Self.two, 200)) == .files(files))
        for empty in ["null\n", "[]\n", "null"] {
            #expect(TailnetInbox.outcome(exit: 0, output: Self.answer(empty, 200)) == .empty)
        }
        for status in [400, 404, 405] {
            #expect(TailnetInbox.outcome(exit: 0, output: Self.answer("404 page not found", status)) == .unknownEndpoint)
        }
        for status in [401, 403] {
            #expect(TailnetInbox.outcome(exit: 0, output: Self.answer("access denied", status)) == .noAccess)
        }
        for status in [500, 502, 503, 302, 418, 0] {
            #expect(TailnetInbox.outcome(exit: 0, output: Self.answer("", status)) == .failed)
        }
        #expect(TailnetInbox.outcome(exit: 7, output: Data()) == .unreachable)
        for exit: Int32 in [6, 28, 52, 56, 143] {
            #expect(TailnetInbox.outcome(exit: exit, output: Self.answer(Self.two, 200)) == .failed)
        }
        for broken in ["", "200", "not json\n200", "{\"Name\":1}\n200", Self.two + "\nabc"] {
            #expect(TailnetInbox.outcome(exit: 0, output: Data(broken.utf8)) == .failed)
        }
        let oversized = Data(repeating: 0x20, count: TailnetInbox.answerLimit) + Self.answer(Self.two, 200)
        #expect(TailnetInbox.outcome(exit: 0, output: oversized) == .failed)
    }

    @Test func aHugeOrNegativeSizeNeverOverflowsTheSpaceCheck() {
        let floor = TailnetInbox.spaceFloor
        #expect(!TailnetInbox.hasSpace(for: 0, staging: floor - 1, destination: nil))
        #expect(!TailnetInbox.hasSpace(for: .max, staging: .max, destination: nil))
        let files = [TailnetInboxFile(name: "a", size: 7), TailnetInboxFile(name: "b", size: -3),
                     TailnetInboxFile(name: "c", size: .max)]
        #expect(TailnetInbox.total(Array(files.prefix(2))) == 7 && TailnetInbox.total(files) == .max)
    }

    @Test func theRecoveryTableHasEveryRowAndComparesNamesByteForByte() {
        let manifest = [TailnetInboxFile(name: "done.bin", size: 10), TailnetInboxFile(name: "partial.bin", size: 99),
                        TailnetInboxFile(name: "odd.bin", size: 50)]
        let inbox = [TailnetInboxFile(name: "partial.bin", size: 99)]
        func row(_ name: String, _ size: Int64) -> TailnetInbox.Recovery {
            TailnetInbox.recovery(name: name, size: size, manifest: manifest, inbox: inbox)
        }
        #expect(row("done.bin", 10) == .publish)
        #expect(row("partial.bin", 40) == .delete && row("partial.bin", 99) == .delete)
        #expect(row("odd.bin", 49) == .setAside && row("stranger.bin", 10) == .setAside)
        #expect(row("Done.bin", 10) == .setAside)
        let composed = "caf\u{E9}.txt"
        let decomposed = "cafe\u{301}.txt"
        #expect(composed == decomposed)
        #expect(TailnetInbox.recovery(
            name: decomposed, size: 1, manifest: [TailnetInboxFile(name: composed, size: 1)], inbox: []) == .setAside)
        #expect(TailnetInbox.recovery(
            name: decomposed, size: 1, manifest: [], inbox: [TailnetInboxFile(name: composed, size: 1)]) == .setAside)
    }

    @Test func onlyAWroteLineWithTheSameSizeConfirmsAFileInCompatibilityMode() {
        let path = "/state/incoming/B/a as b.txt"
        #expect(TailnetInbox.confirms("wrote a as b.txt as \(path) (12 bytes)", path: path, size: 12))
        #expect(TailnetInbox.confirms("wrote a as b.txt (12 bytes)", path: path, size: 12))
        #expect(!TailnetInbox.confirms("wrote a as b.txt as \(path) (12 bytes)", path: path, size: 13))
        #expect(!TailnetInbox.confirms("wrote other.txt as /state/incoming/B/other.txt (12 bytes)", path: path, size: 12))
        #expect(!TailnetInbox.confirms("moved a as b.txt as \(path) (12 bytes)", path: path, size: 12))
        #expect(!TailnetInbox.confirms("wrote a as b.txt as \(path) (many bytes)", path: path, size: 12))
        #expect(!TailnetInbox.confirms("wrote", path: path, size: 0))
    }

    @Test func theMirroredStatusRoundTripsAndHasNoRoomForAFileName() throws {
        let every: [TailnetReceiveStatus] = [
            TailnetReceiveStatus(state: .waiting),
            TailnetReceiveStatus(state: .waiting, compatibility: true, unconfirmed: 3, otherReader: true, unmarked: true),
            TailnetReceiveStatus(state: .inert), TailnetReceiveStatus(state: .notRunning),
            TailnetReceiveStatus(state: .unavailable),
        ] + [.permission, .noSpace, .failing, .folder].map { TailnetReceiveStatus(state: .paused, reason: $0) }
        for status in every {
            #expect(TailnetReceiveStatus(stored: status.stored) == status && !status.text.isEmpty)
            #expect(status.isStopped == (status.state != .waiting))
            let fields = try #require(JSONSerialization.jsonObject(with: Data(status.stored.utf8)) as? [String: Any])
            #expect(Set(fields.keys).isSubset(of: ["state", "reason", "compatibility", "unconfirmed", "otherReader", "unmarked"]))
            #expect(fields.values.compactMap { $0 as? String }.allSatisfy(Self.words.contains))
        }
        #expect(Set(every.map(\.text)).count == every.count)
        #expect(TailnetReceiveStatus(state: .paused, reason: .permission).text.contains("sudo tailscale set --operator=$USER"))
        #expect(TailnetReceiveStatus(stored: "") == nil && TailnetReceiveStatus(stored: #"{"state":"flying"}"#) == nil)
    }
}
