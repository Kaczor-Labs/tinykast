import Foundation

/// What `lstat` or `fstat` says about one path.
struct TailnetFileFacts: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case regular, directory, link, other
    }

    let kind: Kind
    let size: Int64
    let device: Int64
    let inode: UInt64
}

/// A selection as an ordered list of files to send, made by `lstat` alone: planning opens nothing.
struct TailnetSendPlan: Sendable, Equatable {
    struct Item: Sendable, Equatable {
        let path: String
        /// The sanitized name the receiver sees.
        let name: String
        let size: Int64
        let device: Int64
        let inode: UInt64

        /// The descriptor opened at this item's turn is still the regular file that was planned.
        func matches(_ opened: TailnetFileFacts) -> Bool {
            opened.kind == .regular && opened.device == device && opened.inode == inode
        }
    }

    enum Skip: Sendable, Equatable {
        case folder, link, special, unreadable
    }

    let items: [Item]
    let skipped: [Skip]

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    /// A path selected twice is sent once; `lstat` never follows a link.
    init(paths: [String], lstat: (String) -> TailnetFileFacts?) {
        var items: [Item] = []
        var skipped: [Skip] = []
        var seen = Set<String>()
        for path in paths where seen.insert(path).inserted {
            guard let facts = lstat(path) else {
                skipped.append(.unreadable)
                continue
            }
            switch facts.kind {
            case .regular:
                items.append(Item(
                    path: path, name: TailnetFileName.sanitize((path as NSString).lastPathComponent),
                    size: facts.size, device: facts.device, inode: facts.inode))
            case .directory: skipped.append(.folder)
            case .link: skipped.append(.link)
            case .other: skipped.append(.special)
            }
        }
        self.items = items
        self.skipped = skipped
    }
}
