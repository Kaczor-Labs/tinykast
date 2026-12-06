// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's audio device priority: the list rules and the AirPlay rebind.
import Foundation

enum AudioPriorityPolicy {
    /// Long enough for a connect or disconnect burst to end, so only the settled device set counts.
    static let settleDelay: TimeInterval = 0.25
    /// Long enough for macOS to switch to headphones it just connected, which lands after they appear.
    static let placementDelay: TimeInterval = 2
    static let maxListSize = 64
    static let maxIdentifierLength = 512

    private static let forbiddenScalars = CharacterSet.controlCharacters.union(.newlines)

    static func sanitizedUID(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxIdentifierLength,
            !trimmed.unicodeScalars.contains(where: forbiddenScalars.contains)
        else { return nil }
        return trimmed
    }

    static func sanitizedList(_ raw: [Any]) -> [String] {
        var seen = Set<String>()
        var list: [String] = []
        for value in raw {
            guard let uid = sanitizedUID(value), seen.insert(uid).inserted else { continue }
            list.append(uid)
            if list.count >= maxListSize { break }
        }
        return list
    }

    static func sanitizedNames(_ raw: [String: Any]) -> [String: String] {
        raw.reduce(into: [:]) { names, entry in
            guard let uid = sanitizedUID(entry.key), let name = sanitizedUID(entry.value) else { return }
            names[uid] = name
        }
    }

    static func firstAvailable(in list: [String], available: Set<String>) -> String? {
        list.first(where: available.contains)
    }

    /// The device in use, then built-in, then other hardware, then virtual; the given order inside a tier.
    static func initialList(
        available: [String], current: String?, tier: (String) -> AudioPriorityDevice.Tier
    ) -> [String] {
        let unique = sanitizedList(available)
        let rest = unique.enumerated()
            .filter { $0.element != current }
            .sorted { lhs, rhs in
                let (left, right) = (tier(lhs.element).rawValue, tier(rhs.element).rawValue)
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
        return unique.filter { $0 == current } + rest
    }

    /// First when it is the device in use, else above the virtual entries, or last when virtual itself.
    static func placing(
        _ rawUID: String, in list: [String], isCurrent: Bool, tier: (String) -> AudioPriorityDevice.Tier
    ) -> [String] {
        guard let uid = sanitizedUID(rawUID), !list.contains(uid) else { return list }
        if isCurrent { return [uid] + list }
        guard tier(uid) != .virtual, let firstVirtual = list.firstIndex(where: { tier($0) == .virtual })
        else { return list + [uid] }
        var placed = list
        placed.insert(uid, at: firstVirtual)
        return placed
    }

    /// A saved AirPlay entry takes the live session's identifier when receiver and name both match.
    static func rebindingAirPlay(
        _ list: [String], connected: [AudioPriorityDevice], names: [String: String]
    ) -> [String] {
        var live: [UUID: AudioPriorityDevice] = [:]
        var ambiguous = Set<UUID>()
        for device in connected {
            guard let receiver = airPlayReceiver(in: device.uid) else { continue }
            if !device.isAirPlay || device.name.isEmpty || live[receiver] != nil {
                ambiguous.insert(receiver)
            } else {
                live[receiver] = device
            }
        }
        guard !live.isEmpty else { return list }
        var placed = Set<UUID>()
        return list.compactMap { uid in
            guard let receiver = airPlayReceiver(in: uid), !ambiguous.contains(receiver),
                let device = live[receiver], device.uid == uid || names[uid] == device.name
            else { return uid }
            return placed.insert(receiver).inserted ? device.uid : nil
        }
    }

    /// A session identifier reads `<receiver UUID>-<session number>-Audio`; any other shape is no session.
    private static func airPlayReceiver(in uid: String) -> UUID? {
        guard uid.hasSuffix("-Audio") else { return nil }
        let session = uid.dropLast("-Audio".count)
        guard let separator = session.lastIndex(of: "-") else { return nil }
        let receiver = session[..<separator]
        let number = session[session.index(after: separator)...]
        guard receiver.utf8.count == 36, !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) })
        else { return nil }
        return UUID(uuidString: String(receiver))
    }
}
