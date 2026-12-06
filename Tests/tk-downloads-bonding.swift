import Foundation
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadsBondingTests {
    private static let wifi = BondingInterface(bsdName: "en0", isWiFi: true, port: "Wi-Fi", ipv4: ["198.51.100.20"])
    private static let iPhone = BondingInterface(
        bsdName: "en7", isWiFi: false, port: "iPhone USB", ipv4: ["203.0.113.2"])

    @Test(arguments: ["iPhone USB", "iPhone USB 2", "Sam’s iPhone USB", "iphone-usb", "USB (iPhone)"])
    func anIPhoneSharingOverUSBIsMatchedByWholeWords(_ port: String) {
        #expect(BondingPolicy.isIPhoneUSB(port))
    }

    @Test(arguments: ["iPhoneUSB", "USB iPhones Dock", "MyiPhone USB", "iPhone USBC", "iPhone", "USB 10/100 LAN", ""])
    func aPortThatOnlyContainsTheLettersIsNotAnIPhone(_ port: String) {
        #expect(!BondingPolicy.isIPhoneUSB(port))
    }

    @Test func wiFiAndAPluggedInIPhoneBecomeOneAria2cFlag() {
        let pair = BondingPolicy.pair(enabled: true, interfaces: [Self.iPhone, Self.wifi])

        #expect(pair == BondedPair(wifi: "en0", iPhone: "en7"))
        #expect(pair?.arguments == ["--multiple-interface=en0,en7"])
    }

    @Test func nothingIsBondedWithoutTheSwitchOrWithoutBothInterfaces() {
        var asleep = Self.iPhone
        asleep.ipv4 = ["169.254.10.2"]
        var dock = Self.iPhone
        dock.port = "USB iPhones Dock"

        #expect(BondingPolicy.pair(enabled: false, interfaces: [Self.wifi, Self.iPhone]) == nil)
        #expect(BondingPolicy.pair(enabled: true, interfaces: [Self.wifi]) == nil)
        #expect(BondingPolicy.pair(enabled: true, interfaces: [Self.iPhone]) == nil)
        #expect(BondingPolicy.pair(enabled: true, interfaces: [Self.wifi, asleep]) == nil)
        #expect(BondingPolicy.pair(enabled: true, interfaces: [Self.wifi, dock]) == nil)
    }

    @Test func anInterfaceNameThatCouldCarryAFlagNeverReachesTheCommandLine() {
        var forged = Self.iPhone
        forged.bsdName = "en7 --rpc-listen-all=true"

        #expect(BondingPolicy.pair(enabled: true, interfaces: [Self.wifi, forged]) == nil)
    }

    @Test func aBondedMediaDownloadPassesTheFlagToAria2cOnly() {
        let destination = URL(filePath: "/tmp/out")
        let bonded = MediaArguments.download(
            source: "https://example.com/v", destination: destination, format: .video,
            aria2Path: "/opt/tools/aria2c", bonding: ["--multiple-interface=en0,en7"])
        let plain = MediaArguments.download(
            source: "https://example.com/v", destination: destination, format: .video,
            bonding: ["--multiple-interface=en0,en7"])

        let flag = bonded.firstIndex(of: "--downloader-args").map { bonded[$0 + 1] }
        #expect(flag == "aria2c:-x 16 -s 16 -k 1M --file-allocation=none --multiple-interface=en0,en7")
        #expect(bonded.contains("/opt/tools/aria2c"))
        #expect(!plain.joined(separator: " ").contains("multiple-interface"))
        #expect(bonded.suffix(2) == ["--", "https://example.com/v"])
    }

    @Test func theIPhoneMarkLastsOnlyWhileBothInterfacesAreUp() {
        final class Network {
            var interfaces: [BondingInterface]
            init(_ interfaces: [BondingInterface]) { self.interfaces = interfaces }
        }
        let network = Network([Self.wifi, Self.iPhone])
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let state = BondingState(interfaces: { network.interfaces }, now: { now })
        let running = DownloadJob(id: "a", kind: "video", source: "s", title: "s", state: .running, created: now)

        #expect(state.startDownload("a", enabled: true) == ["--multiple-interface=en0,en7"])
        #expect(state.startTorrents(enabled: true) == ["--multiple-interface=en0,en7"])
        #expect(state.downloadsBonded([running]))
        #expect(state.torrentsBonded)

        network.interfaces = [Self.wifi]
        now += 2
        #expect(!state.downloadsBonded([running]))
        #expect(!state.torrentsBonded)

        network.interfaces = [Self.wifi, Self.iPhone]
        now += 2
        var done = running
        done.state = .done
        #expect(!state.downloadsBonded([done]))
        #expect(state.startDownload("b", enabled: false).isEmpty)
    }
}
