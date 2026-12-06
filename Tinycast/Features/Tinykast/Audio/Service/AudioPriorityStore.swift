import Foundation

/// The two ranked lists and the last known device names, kept as JSON in the add-ons' value store.
@MainActor
struct AudioPriorityStore {
    let values: TinykastValueStore

    var names: [String: String] {
        AudioPriorityPolicy.sanitizedNames(Self.decoded(values.string(Self.namesKey)) as? [String: Any] ?? [:])
    }

    func list(for direction: AudioPriorityDevice.Direction) -> [String] {
        AudioPriorityPolicy.sanitizedList(Self.decoded(values.string(Self.key(direction))) as? [Any] ?? [])
    }

    func save(_ list: [String], for direction: AudioPriorityDevice.Direction) {
        guard list != self.list(for: direction) else { return }
        values.set(list.isEmpty ? nil : Self.encoded(list), for: Self.key(direction))
    }

    func save(names: [String: String]) {
        guard names != self.names else { return }
        values.set(names.isEmpty ? nil : Self.encoded(names), for: Self.namesKey)
    }

    private static let namesKey = "audio.priority.names"

    private static func key(_ direction: AudioPriorityDevice.Direction) -> String {
        "audio.priority.\(direction.rawValue).list"
    }

    private static func decoded(_ text: String?) -> Any? {
        text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    }

    private static func encoded(_ value: Any) -> String? {
        (try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
    }
}
