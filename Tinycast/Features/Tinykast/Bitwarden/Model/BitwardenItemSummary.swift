import Foundation

/// One vault item as the index keeps it: metadata only, never a password, TOTP seed or note.
struct BitwardenItemSummary: Sendable, Equatable, Identifiable {
    enum Kind: Int, Sendable, Equatable {
        case login = 1
    }

    /// The item's UUID, lowercased, the only handle a later `bw get item` is given.
    let id: String
    let type: Kind
    let name: String
    let username: String?
    let uriHosts: [String]
    let favorite: Bool
    let hasTotp: Bool
    /// The item asks for the master password again before a secret leaves it.
    let reprompt: Bool
}
