import CryptoKit
import Foundation

/// What `stat` says about a file, compared before its bytes are read and hashed.
struct EditorDiskIdentity: Sendable, Equatable {
    var device: UInt64
    var inode: UInt64
    var size: Int64
    var mtimeNanoseconds: Int64
}

/// The disk state the buffer was last in step with; the digest decides, the identity is a shortcut.
struct EditorBaseline: Sendable, Equatable {
    var identity: EditorDiskIdentity?
    var digest: String

    /// Bytes are compared by hash, never as text: canonically equal strings can differ on disk.
    static func digest(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
