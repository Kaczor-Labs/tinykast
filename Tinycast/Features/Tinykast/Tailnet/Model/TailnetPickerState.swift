import Foundation

/// The device picker's whole behaviour: which row is selected, what is listed, and how it ends.
struct TailnetPickerState: Sendable, Equatable {
    enum Key: Sendable, Equatable {
        case up, down, confirm, cancel, delete
        case text(String)

        /// A key-down as AppKit reports it; nil for a key the picker does not take.
        init?(keyCode: UInt16, characters: String?) {
            switch keyCode {
            case 126: self = .up
            case 125: self = .down
            case 36, 76: self = .confirm
            case 53: self = .cancel
            case 51: self = .delete
            default:
                guard let characters, !characters.isEmpty,
                      characters.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control && $0.value < 0xF700 })
                else { return nil }
                self = .text(characters)
            }
        }
    }

    enum Outcome: Sendable, Equatable {
        case open
        case picked(TailnetPeer)
        case cancelled
    }

    let peers: [TailnetPeer]
    private(set) var query = ""
    /// An index into `visible`.
    private(set) var selection = 0

    init(peers: [TailnetPeer]) { self.peers = peers }

    var visible: [TailnetPeer] { peers.filter { $0.matches(query) } }

    var selected: TailnetPeer? {
        let rows = visible
        return rows.indices.contains(selection) ? rows[selection] : nil
    }

    mutating func handle(_ key: Key) -> Outcome {
        switch key {
        case .up: selection = max(0, selection - 1)
        case .down: selection = min(max(0, visible.count - 1), selection + 1)
        case .confirm: return selected.map(Outcome.picked) ?? .open
        case .cancel: return .cancelled
        case .delete: retype(String(query.dropLast()))
        case .text(let text):
            // A digit picks its row only before a filter begins, since device names carry digits too.
            if query.isEmpty, let row = Int(text), (1...9).contains(row), visible.indices.contains(row - 1) {
                return .picked(visible[row - 1])
            }
            retype(query + text)
        }
        return .open
    }

    /// A click on a listed row.
    func pick(_ id: TailnetPeer.ID) -> Outcome {
        visible.first { $0.id == id }.map(Outcome.picked) ?? .open
    }

    private mutating func retype(_ text: String) {
        guard text != query else { return }
        query = text
        selection = 0
    }
}
