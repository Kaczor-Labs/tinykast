// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's audio device priority: the cases its list rules are held to.
import Foundation
import Testing

@testable import Tinycast

struct AudioPriorityPolicyTests {
    private static let tiers: [String: AudioPriorityDevice.Tier] = [
        "speakers": .builtIn, "mic": .builtIn, "loopback": .virtual, "group": .virtual
    ]
    private static let room = "Living Room"
    private static let receiver = "E8C4B808-3A80-4A04-A1C2-61F7A8526DF9"
    private static let older = "\(receiver)-1-Audio"
    private static let previous = "\(receiver)-15-Audio"
    private static let live = "\(receiver)-123-Audio"
    private static let other = "9620E146-7914-4CA3-876D-B0199343C994-1-Audio"
    private static let ranked = [older, "speakers", previous, other]

    private static func tier(_ uid: String) -> AudioPriorityDevice.Tier { tiers[uid] ?? .hardware }

    private static func rebound(_ list: [String], _ devices: [(uid: String, name: String, airPlay: Bool)]) -> [String] {
        AudioPriorityPolicy.rebindingAirPlay(
            list,
            connected: devices.map {
                AudioPriorityDevice(uid: $0.uid, name: $0.name, direction: .output, isAirPlay: $0.airPlay)
            },
            names: [older: room, previous: room, other: room])
    }

    @Test func priorityFallsThroughDevicesThatAreNotConnected() {
        let available: Set = ["speakers", "display"]
        #expect(
            AudioPriorityPolicy.firstAvailable(in: ["offline", "display", "speakers"], available: available)
                == "display")
        #expect(AudioPriorityPolicy.firstAvailable(in: ["offline"], available: available) == nil)
    }

    @Test func aNewListStartsWithTheCurrentDeviceThenBuiltInHardwareAndVirtual() {
        #expect(
            AudioPriorityPolicy.initialList(
                available: ["loopback", "display", "speakers", "dac"], current: "dac", tier: Self.tier)
                == ["dac", "speakers", "display", "loopback"])
        #expect(
            AudioPriorityPolicy.initialList(available: ["speakers", "loopback"], current: "loopback", tier: Self.tier)
                == ["loopback", "speakers"])
    }

    @Test(arguments: [
        ("headphones", ["speakers", "display"], true, ["headphones", "speakers", "display"]),
        ("display", ["speakers", "loopback"], false, ["speakers", "display", "loopback"]),
        ("group", ["loopback", "speakers"], false, ["loopback", "speakers", "group"]),
        ("speakers", ["offline", "speakers"], true, ["offline", "speakers"])
    ])
    func aNewDeviceGoesFirstWhenInUseElseBelowHardware(
        _ uid: String, _ list: [String], _ isCurrent: Bool, _ expected: [String]
    ) {
        #expect(AudioPriorityPolicy.placing(uid, in: list, isCurrent: isCurrent, tier: Self.tier) == expected)
    }

    @Test func aReconnectedAirPlayReceiverReclaimsItsHighestSlotOnce() {
        let session = (uid: Self.live, name: Self.room, airPlay: true)
        #expect(Self.rebound(Self.ranked, [session]) == [Self.live, "speakers", Self.other])
        #expect(Self.rebound(Self.ranked + [Self.live], [session]) == [Self.live, "speakers", Self.other])
    }

    @Test func anAirPlayEntryStaysPutUnlessExactlyOneMatchingSessionIsLive() {
        #expect(Self.rebound(Self.ranked, []) == Self.ranked)
        #expect(Self.rebound(Self.ranked, [(Self.live, Self.room, false)]) == Self.ranked)
        #expect(Self.rebound(Self.ranked, [(Self.live, "Other receiver", true)]) == Self.ranked)
        #expect(Self.rebound(Self.ranked, [(Self.live, Self.room, true), (Self.previous, Self.room, true)]) == Self.ranked)
        let usb = ["usb-a", "speakers", "usb-b"]
        #expect(Self.rebound(usb, [("usb-b", "USB Audio", false)]) == usb)
    }

    @Test(arguments: [
        "airplay-204-Audio", "\(receiver)--Audio", "\(receiver)-word-Audio", "\(receiver)-1-Audio-more"
    ])
    func anUnknownSessionFormatLeavesTheOrderAlone(_ uid: String) {
        #expect(Self.rebound(Self.ranked, [(uid, Self.room, true)]) == Self.ranked)
    }

    @Test func aStoredListKeepsEachUsableDeviceOnceInOrder() {
        let long = String(repeating: "x", count: 513)
        let raw: [Any] = ["a", " b ", "a", "\n", long, "bad\u{7}uid", 7, "c"]
        #expect(AudioPriorityPolicy.sanitizedList(raw) == ["a", "b", "c"])
    }

    @Test func aStoredListIsCappedAtSixtyFourDevices() {
        let raw = (0..<100).map { "device-\($0)" }
        #expect(AudioPriorityPolicy.sanitizedList(raw) == Array(raw.prefix(64)))
    }

    @Test func storedNamesDropUnusableIdentifiersAndNames() {
        let raw: [String: Any] = ["a": "Speakers", "b": 4, "bad\u{7}": "Name", "c": "line\nbreak", "d": " DAC "]
        #expect(AudioPriorityPolicy.sanitizedNames(raw) == ["a": "Speakers", "d": "DAC"])
    }
}
