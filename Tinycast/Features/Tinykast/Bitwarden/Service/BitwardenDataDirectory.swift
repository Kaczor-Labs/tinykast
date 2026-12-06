import Darwin
import Foundation
import Synchronization

/// The add-on's own `bw` data, under the channel's Application Support folder, private to the user.
struct BitwardenDataDirectory: Sendable, Equatable {
    /// `<Application Support>/<bundle id>/Bitwarden`, kept out of backups.
    let root: URL
    /// `BITWARDENCLI_APPDATA_DIR`: never the user's terminal `bw` folder.
    let appData: URL

    static func prepare(in base: URL, owner: uid_t) throws(BitwardenErrorCode) -> BitwardenDataDirectory {
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        } catch {
            throw .dataDirectoryUnsafe
        }
        var root = base.appending(path: "Bitwarden", directoryHint: .isDirectory)
        let appData = appData(in: base)
        try ensurePrivate(root, owner: owner)
        try ensurePrivate(appData, owner: owner)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try root.setResourceValues(values)
        } catch {
            throw .dataDirectoryUnsafe
        }
        return BitwardenDataDirectory(root: root, appData: appData)
    }

    /// The folder's path alone, for the Settings process, which never creates or opens it.
    static func appData(in base: URL) -> URL {
        base.appending(path: "Bitwarden", directoryHint: .isDirectory).appending(path: "bw", directoryHint: .isDirectory)
    }

    /// A real folder of the user's with no group or world bits, checked without following a link.
    static func ensurePrivate(_ url: URL, owner: uid_t) throws(BitwardenErrorCode) {
        // A trailing slash would make `lstat` follow a symlink to its target.
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard mkdir(path, 0o700) == 0 || errno == EEXIST else { throw .dataDirectoryUnsafe }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == owner,
              info.st_mode & 0o077 == 0
        else { throw .dataDirectoryUnsafe }
    }
}

/// `flock` on `Bitwarden/owner.lock`: one module per data folder, held until `release`.
final class BitwardenOwnerLock: Sendable {
    private let descriptor: Mutex<Int32?>

    private init(_ descriptor: Int32) { self.descriptor = Mutex(descriptor) }

    static func acquire(in root: URL) throws(BitwardenErrorCode) -> BitwardenOwnerLock {
        let path = root.appending(path: "owner.lock").path(percentEncoded: false)
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw .dataDirectoryUnsafe }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw .alreadyRunning
        }
        return BitwardenOwnerLock(fd)
    }

    func release() {
        guard let fd = descriptor.withLock({ value -> Int32? in
            defer { value = nil }
            return value
        }) else { return }
        flock(fd, LOCK_UN)
        close(fd)
    }

    deinit { release() }
}
