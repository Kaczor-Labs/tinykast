import Foundation
import Testing

@testable import Tinycast

struct TailnetPeerTests {
    private typealias Support = TailnetTestSupport

    private static func list(_ peers: [[String: Any]], backend: String = "Running") throws -> TailnetPeerList {
        try TailnetPeerList(status: Support.status(backend: backend, peers: peers))
    }

    @Test func eligibleDevicesAreListedByNameWithTheirAddressAndPath() throws {
        let list = try Self.list([
            Support.node("phone-1", os: "iOS", addresses: ["2001:db8::20"], direct: false),
            Support.node("Linux-1", os: "linux", addresses: ["2001:db8::30", "192.0.2.30"]),
            Support.node("mac-1")
        ])

        #expect(list.isRunning)
        #expect(list.peers == [
            TailnetPeer(id: "n-Linux-1", name: "Linux-1", os: "linux", address: "192.0.2.30", isRelayed: false),
            TailnetPeer(id: "n-mac-1", name: "mac-1", os: "macOS", address: "192.0.2.10", isRelayed: false),
            TailnetPeer(id: "n-phone-1", name: "phone-1", os: "iOS", address: "2001:db8::20", isRelayed: true)
        ])
        #expect(list.peers.map(\.symbol) == ["server.rack", "laptopcomputer", "iphone"])
    }

    @Test func thisDeviceIsNeverListed() throws {
        let list = try Self.list([Support.node("mac-1")])

        #expect(!list.peers.contains { $0.name == "this-mac" })
    }

    @Test(arguments: [
        "offline", "unknown", "another user", "tagged", "shared in", "no address", "not an address", "nameless"
    ])
    func eachConditionAloneKeepsADeviceOut(_ reason: String) throws {
        let excluded: [String: Any] = switch reason {
        case "offline": Support.node("other", target: 5)
        case "unknown": Support.node("other", target: 0)
        case "another user": Support.node("other", user: Support.ownUser + 1)
        case "tagged": Support.node("other", tags: ["tag:server"])
        case "shared in": Support.node("other", sharee: true)
        case "no address": Support.node("other", addresses: [])
        case "not an address": Support.node("other", addresses: ["mac-1.tailnet.example"])
        default: Support.node("", hostName: "")
        }

        let list = try Self.list([Support.node("mac-1"), excluded])

        #expect(list.peers.map(\.name) == ["mac-1"])
    }

    @Test func anUntaggedUnsharedDeviceOfTheSameUserStaysIn() throws {
        let list = try Self.list([Support.node("mac-1", tags: [], sharee: false)])

        #expect(list.peers.map(\.name) == ["mac-1"])
    }

    @Test func aDeviceWithoutADNSNameGoesByItsHostName() throws {
        var node = Support.node("ignored", hostName: "office-mac")
        node["DNSName"] = ""

        #expect(try Self.list([node]).peers.map(\.name) == ["office-mac"])
    }

    @Test(arguments: ["Stopped", "NeedsLogin", "Starting", ""])
    func aBackendThatIsNotRunningIsSaid(_ state: String) throws {
        #expect(try !Self.list([Support.node("mac-1")], backend: state).isRunning)
    }

    @Test func anAnswerThatIsNoStatusIsRefused() {
        #expect(throws: (any Error).self) { try TailnetPeerList(status: Data("not json".utf8)) }
    }

    @Test func aFilterMatchesNameOrSystemWhateverTheCase() {
        let peer = TailnetPeer(id: "1", name: "mac-1", os: "macOS", address: "192.0.2.10", isRelayed: false)

        #expect(peer.matches("") && peer.matches("MAC") && peer.matches("os") && !peer.matches("linux"))
    }
}

struct TailnetArgumentsTests {
    @Test func aFileIsSentFromStandardInputUnderItsNameToTheAddress() {
        #expect(TailnetArguments.send(name: "photo.jpg", address: "192.0.2.10")
            == ["file", "cp", "--name=photo.jpg", "-", "192.0.2.10:"])
        #expect(TailnetArguments.status == ["status", "--json"])
    }

    @Test func aFolderIsArchivedByAPathNoNameCanTurnIntoAnOptionOrADirective() {
        #expect(TailnetArguments.archive(path: "/files/photos") == [
            "--format", "zip", "--options", "zip:compression=store", "--no-mac-metadata", "-s", "|^\\./||S",
            "-cf", "-", "-C", "/files", "--", "./photos"
        ])
        for name in ["-L", "-Cx", "@x", "--", "-"] {
            #expect(TailnetArguments.archive(path: "/files/" + name)?.suffix(4) == ["-C", "/files", "--", "./" + name])
        }
        #expect(TailnetArguments.archive(path: "/top")?.suffix(4) == ["-C", "/", "--", "./top"])
        for path in ["/", "", "relative/folder", "/files/..", "/files/."] {
            #expect(TailnetArguments.archive(path: path) == nil)
        }
    }

    @Test func anIPv6AddressIsBracketed() {
        #expect(TailnetArguments.send(name: "a.txt", address: "2001:db8::10")?.last == "[2001:db8::10]:")
    }

    @Test func aNameThatStartsWithADashStaysInsideItsFlag() {
        #expect(TailnetArguments.send(name: "-rf", address: "192.0.2.10")?[2] == "--name=-rf")
    }

    @Test(arguments: ["", "mac-1", "mac-1.tailnet.example", "192.0.2.10;id", "192.0.2.10 ", "[2001:db8::10]", "-o"])
    func aTargetThatIsNoBareAddressIsRefused(_ target: String) {
        #expect(TailnetArguments.send(name: "a.txt", address: target) == nil)
    }
}

struct TailnetFileNameTests {
    @Test(arguments: ["report.pdf", "Zażółć gęślą jaźń.txt", "日本語.md", "a b (2).tar.gz", "noextension"])
    func aCleanNameComesBackUnchanged(_ name: String) {
        #expect(TailnetFileName.sanitize(name) == name)
    }

    @Test(arguments: [
        ("../../etc/passwd", "_._.._etc_passwd"), ("a/b\\c:d*e\"f<g>h|i", "a_b_c_d_e_f_g_h_i"), (".zshrc", "_zshrc"),
        ("..", "_."), (".", "_"), ("", "file"), ("   ", "file"), ("  padded.txt  ", "padded.txt"),
        ("evil\u{202E}fdp.exe", "evilfdp.exe"), ("tab\tnew\nline\u{0}.txt", "tabnewline.txt"),
        ("e\u{301}.txt", "\u{E9}.txt"), ("download.partial", "download.partial_"), ("gone.DELETED", "gone.DELETED_")
    ])
    func anUnsafeNameIsMadeSafe(_ name: String, _ expected: String) {
        #expect(TailnetFileName.sanitize(name) == expected)
        #expect(TailnetFileName.sanitize(expected) == expected)
    }

    @Test(arguments: [
        (".partial." + String(repeating: "x", count: 40), ".partia_"),
        (".DELETED   " + String(repeating: "x", count: 40), ".DELETE_")
    ])
    func aCutThatLandsOnAReservedEndingIsEscapedWithinTheLimit(_ ending: String, _ expected: String) {
        let stem = String(repeating: "a", count: TailnetFileName.maxBytes - 8)

        let cut = TailnetFileName.sanitize(stem + ending)

        #expect(cut == stem + expected && cut.utf8.count == TailnetFileName.maxBytes)
        #expect(TailnetFileName.sanitize(cut) == cut)
    }

    @Test func aLongNameIsCutToTheLimitAndKeepsItsExtension() {
        let cut = TailnetFileName.sanitize(String(repeating: "ż", count: 200) + ".jpeg")

        #expect(cut.utf8.count <= TailnetFileName.maxBytes && cut.utf8.count > TailnetFileName.maxBytes - 2)
        #expect(cut.hasSuffix(".jpeg") && cut.hasPrefix("żż"))
        #expect(TailnetFileName.sanitize(String(repeating: "a", count: 400)).utf8.count == TailnetFileName.maxBytes)
    }
}
