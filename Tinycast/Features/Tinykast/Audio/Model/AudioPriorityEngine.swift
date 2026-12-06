// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's audio device priority: the settle delay and a new device's grace.
import Foundation

/// Decides when the default device changes: fed every inventory and the time, it answers with switches.
struct AudioPriorityEngine: Sendable {
    typealias Direction = AudioPriorityDevice.Direction

    struct Switch: Equatable, Sendable {
        let uid: String
        let direction: Direction
    }

    private struct Lane: Sendable {
        var enabled = false
        var list: [String] = []
        var settled: Set<String>?
        var pending: Set<String>?
        /// Set when the user turned the lane on or edited its list, which enforces without a hardware change.
        var edited = false
        /// Never-ranked devices and when each gets its place; priority does not override one meanwhile.
        var unplaced: [String: Date] = [:]
    }

    private var lanes: [Direction: Lane] = [:]
    private var snapshot: AudioPrioritySnapshot?
    private var enforceAt: Date?
    private(set) var names: [String: String]

    init(lists: [Direction: [String]] = [:], names: [String: String] = [:], enabled: Set<Direction>) {
        self.names = names
        for direction in Direction.allCases {
            lanes[direction] = Lane(enabled: enabled.contains(direction), list: lists[direction] ?? [])
        }
    }

    var nextWake: Date? {
        (lanes.values.flatMap { $0.unplaced.values } + [enforceAt].compactMap { $0 }).min()
    }

    func list(for direction: Direction) -> [String] { lanes[direction]?.list ?? [] }

    mutating func setEnabled(_ enabled: Set<Direction>, now: Date) {
        for direction in Direction.allCases {
            let isOn = enabled.contains(direction)
            guard var lane = lanes[direction], lane.enabled != isOn else { continue }
            lane = Lane(enabled: isOn, list: lane.list, edited: isOn)
            lanes[direction] = lane
            guard isOn, let snapshot else { continue }
            takeBaseline(snapshot, for: direction, now: now)
        }
        refreshNames()
    }

    mutating func setList(_ list: [String], for direction: Direction, now: Date) {
        let sanitized = AudioPriorityPolicy.sanitizedList(list)
        guard var lane = lanes[direction], lane.list != sanitized else { return }
        lane.list = sanitized
        for uid in sanitized { lane.unplaced[uid] = nil }
        if lane.enabled {
            lane.edited = true
            enforceAt = now + AudioPriorityPolicy.settleDelay
        }
        lanes[direction] = lane
        refreshNames()
    }

    mutating func ingest(_ inventory: AudioPrioritySnapshot, now: Date) {
        var usable = inventory
        usable.devices.removeAll { AudioPriorityPolicy.sanitizedUID($0.uid) != $0.uid }
        snapshot = usable
        for direction in Direction.allCases where lanes[direction]?.enabled == true {
            if lanes[direction]?.settled == nil {
                takeBaseline(usable, for: direction, now: now)
            } else {
                lanes[direction]?.pending = Set(usable.devices(direction).map(\.uid))
                merge(direction, now: now)
                enforceAt = now + AudioPriorityPolicy.settleDelay
            }
        }
        refreshNames()
    }

    mutating func tick(now: Date) -> [Switch] {
        var switches: [Switch] = []
        if let due = enforceAt, due <= now {
            enforceAt = nil
            for direction in Direction.allCases {
                if let uid = enforce(direction, now: now) { switches.append(Switch(uid: uid, direction: direction)) }
            }
        }
        for direction in Direction.allCases { placeDue(direction, now: now) }
        refreshNames()
        return switches
    }

    /// An empty inventory precedes the first real one, so it is never the baseline.
    private mutating func takeBaseline(_ inventory: AudioPrioritySnapshot, for direction: Direction, now: Date) {
        let available = Set(inventory.devices(direction).map(\.uid))
        guard !available.isEmpty, var lane = lanes[direction] else { return }
        lane.settled = available
        lanes[direction] = lane
        merge(direction, now: now)
        if lane.edited { enforceAt = now + AudioPriorityPolicy.settleDelay }
    }

    private mutating func merge(_ direction: Direction, now: Date) {
        guard let snapshot, var lane = lanes[direction] else { return }
        let devices = snapshot.devices(direction)
        if lane.list.isEmpty {
            lane.list = AudioPriorityPolicy.initialList(
                available: devices.map(\.uid), current: snapshot.current[direction], tier: tier(direction))
        } else {
            if direction == .output {
                lane.list = AudioPriorityPolicy.rebindingAirPlay(lane.list, connected: devices, names: names)
            }
            for uid in lane.list { lane.unplaced[uid] = nil }
            for device in devices where !lane.list.contains(device.uid) && lane.unplaced[device.uid] == nil {
                lane.unplaced[device.uid] = now + AudioPriorityPolicy.placementDelay
            }
        }
        lanes[direction] = lane
    }

    private mutating func enforce(_ direction: Direction, now: Date) -> String? {
        guard var lane = lanes[direction], lane.enabled, let snapshot else { return nil }
        let changed = lane.edited || (lane.pending.map { $0 != lane.settled } ?? false)
        lane.settled = lane.pending ?? lane.settled
        lane.pending = nil
        lane.edited = false
        lanes[direction] = lane
        merge(direction, now: now)
        guard changed, let merged = lanes[direction] else { return nil }
        let current = snapshot.current[direction]
        if let current, merged.unplaced[current] != nil { return nil }
        let available = Set(snapshot.devices(direction).map(\.uid))
        let target = AudioPriorityPolicy.firstAvailable(in: merged.list, available: available)
        return target == current ? nil : target
    }

    private mutating func placeDue(_ direction: Direction, now: Date) {
        guard var lane = lanes[direction], let snapshot else { return }
        let available = Set(snapshot.devices(direction).map(\.uid))
        for uid in lane.unplaced.filter({ $0.value <= now }).keys.sorted() {
            lane.unplaced[uid] = nil
            guard available.contains(uid) else { continue }
            lane.list = AudioPriorityPolicy.placing(
                uid, in: lane.list, isCurrent: uid == snapshot.current[direction], tier: tier(direction))
        }
        lane.list = AudioPriorityPolicy.sanitizedList(lane.list)
        lanes[direction] = lane
    }

    /// A device that is not connected now counts as plain hardware.
    private func tier(_ direction: Direction) -> (String) -> AudioPriorityDevice.Tier {
        let tiers = Dictionary(
            (snapshot?.devices(direction) ?? []).map { ($0.uid, $0.tier) }, uniquingKeysWith: { first, _ in first })
        return { tiers[$0] ?? .hardware }
    }

    private mutating func refreshNames() {
        let ranked = Set(lanes.values.flatMap(\.list))
        var kept = names.filter { ranked.contains($0.key) }
        for device in snapshot?.devices ?? [] where ranked.contains(device.uid) {
            if let name = AudioPriorityPolicy.sanitizedUID(device.name) { kept[device.uid] = name }
        }
        names = kept
    }
}
