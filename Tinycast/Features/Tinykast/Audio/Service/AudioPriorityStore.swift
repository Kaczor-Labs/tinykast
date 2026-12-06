import Foundation

/// The two ranked lists and the last known device names, in the add-ons' preferences.
@MainActor
struct AudioPriorityStore {
    let preferences: TinykastPreferences

    var names: [String: String] {
        AudioPriorityPolicy.sanitizedNames(preferences.value(Self.namesKey) as? [String: Any] ?? [:])
    }

    func list(for direction: AudioPriorityDevice.Direction) -> [String] {
        AudioPriorityPolicy.sanitizedList(preferences.value(Self.key(direction)) as? [Any] ?? [])
    }

    func save(_ list: [String], for direction: AudioPriorityDevice.Direction) {
        guard list != self.list(for: direction) else { return }
        preferences.set(list.isEmpty ? nil : list, for: Self.key(direction))
    }

    func save(names: [String: String]) {
        guard names != self.names else { return }
        preferences.set(names.isEmpty ? nil : names, for: Self.namesKey)
    }

    private static let namesKey = "audio.priority.names"

    private static func key(_ direction: AudioPriorityDevice.Direction) -> String {
        "audio.priority.\(direction.rawValue).list"
    }
}
