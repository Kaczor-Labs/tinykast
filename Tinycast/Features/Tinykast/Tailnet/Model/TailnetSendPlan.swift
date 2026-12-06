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

/// A selection as an ordered list of files and folders to send, by `lstat` alone: planning opens nothing.
struct TailnetSendPlan: Sendable, Equatable {
    struct Item: Sendable, Equatable {
        enum Kind: Sendable, Equatable {
            case file, folder
        }

        let path: String
        /// The sanitized name the receiver sees; a folder's ends in `.zip`.
        let name: String
        /// A file's size, or the sum of the regular files in a folder's tree.
        let size: Int64
        let device: Int64
        let inode: UInt64
        var kind = Kind.file
        /// Everything under a folder; zero for a file.
        var entries = 0

        /// The descriptor opened at this item's turn is still the file or folder that was planned.
        func matches(_ opened: TailnetFileFacts) -> Bool {
            opened.kind == (kind == .folder ? .directory : .regular) && opened.device == device && opened.inode == inode
        }
    }

    enum Skip: Sendable, Equatable {
        case link, special, unreadable
    }

    let items: [Item]
    let skipped: [Skip]

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    /// A path selected twice is sent once; `lstat` never follows a link; `list` names a folder's entries.
    init(paths: [String], lstat: (String) -> TailnetFileFacts?, list: (String) -> [String]?) {
        var items: [Item] = []
        var skipped: [Skip] = []
        var seen = Set<String>()
        for path in paths.map(Self.trimmed) where seen.insert(path).inserted {
            guard let facts = lstat(path) else {
                skipped.append(.unreadable)
                continue
            }
            let name = (path as NSString).lastPathComponent
            switch facts.kind {
            case .regular:
                items.append(Item(
                    path: path, name: TailnetFileName.sanitize(name), size: facts.size, device: facts.device,
                    inode: facts.inode))
            case .directory where TailnetArguments.archive(path: path) != nil:
                let tree = Self.walk(path, lstat: lstat, list: list)
                items.append(Item(
                    path: path, name: TailnetFileName.sanitize(name + ".zip"), size: tree.bytes, device: facts.device,
                    inode: facts.inode, kind: .folder, entries: tree.entries))
            case .link: skipped.append(.link)
            case .directory, .other: skipped.append(.special)
            }
        }
        self.items = items
        self.skipped = skipped
    }

    /// A trailing slash would make `lstat` and `O_NOFOLLOW` follow a link to a folder.
    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// One pass over a folder's tree, by `lstat`, holding no more than one folder's listing at a time.
    private static func walk(
        _ root: String, lstat: (String) -> TailnetFileFacts?, list: (String) -> [String]?
    ) -> (bytes: Int64, entries: Int) {
        var bytes: Int64 = 0
        var entries = 0
        var pending = [root]
        while let folder = pending.popLast(), !Task.isCancelled {
            for name in list(folder) ?? [] {
                let path = folder + "/" + name
                guard let facts = lstat(path) else { continue }
                entries += 1
                switch facts.kind {
                case .regular:
                    // Sparse files can claim more bytes than a count can hold.
                    let sum = bytes.addingReportingOverflow(max(0, facts.size))
                    bytes = sum.overflow ? .max : sum.partialValue
                case .directory: pending.append(path)
                case .link, .other: break
                }
            }
        }
        return (bytes, entries)
    }
}
