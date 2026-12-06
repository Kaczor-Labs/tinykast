import Foundation

/// One file waiting in the daemon's inbox, as the daemon lists it.
struct TailnetInboxFile: Codable, Equatable, Sendable {
    let name: String
    let size: Int64

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case size = "Size"
    }
}

/// What one request to the daemon's inbox endpoint said, and so what the receiver does next.
enum TailnetWaiterOutcome: Equatable, Sendable {
    case files([TailnetInboxFile])
    /// The wait ran out with nothing in the inbox.
    case empty
    /// This daemon does not know the endpoint, so the CLI waits instead.
    case unknownEndpoint
    /// No write access to the daemon; the CLI would be refused the same way.
    case noAccess
    /// Nothing listens on the socket: the daemon stopped or is restarting.
    case unreachable
    case failed
}

/// The inbox rules: the waiter's answer, the space a batch needs, what a broken batch becomes.
enum TailnetInbox {
    enum Recovery: Equatable, Sendable {
        case publish, delete, setAside
    }

    static let answerLimit = 1 << 20
    static let spaceFloor: Int64 = 256 << 20
    static let manifestName = ".manifest"
    private static let curlCouldNotConnect: Int32 = 7
    private static let wrotePrefix = "wrote "
    private static let wroteSuffix = " bytes)"

    /// `output` is the body, a newline and the HTTP status, as `-w "\n%{http_code}"` writes it.
    static func outcome(exit: Int32, output: Data) -> TailnetWaiterOutcome {
        guard exit == 0 else { return exit == curlCouldNotConnect ? .unreachable : .failed }
        guard output.count <= answerLimit, let split = output.lastIndex(of: 0x0A),
              let status = Int(String(decoding: output[output.index(after: split)...], as: UTF8.self))
        else { return .failed }
        switch status {
        case 200:
            do {
                // The daemon answers `null` when the wait ran out.
                let list = try JSONDecoder().decode([TailnetInboxFile]?.self, from: output[..<split]) ?? []
                return list.isEmpty ? .empty : .files(list)
            } catch {
                return .failed
            }
        case 400, 404, 405: return .unknownEndpoint
        case 401, 403: return .noAccess
        default: return .failed
        }
    }

    static func total(_ files: [TailnetInboxFile]) -> Int64 {
        files.reduce(0) { sum, file in
            let next = sum.addingReportingOverflow(max(0, file.size))
            return next.overflow ? .max : next.partialValue
        }
    }

    /// Room for the batch and a floor in staging, and on the folder's volume when it is another.
    static func hasSpace(for batch: Int64, staging: Int64, destination: Int64?) -> Bool {
        let needed = batch.addingReportingOverflow(spaceFloor)
        guard !needed.overflow else { return false }
        return staging >= needed.partialValue && (destination ?? .max) >= needed.partialValue
    }

    /// A staged file after a mover that did not finish; nothing unexplained is ever deleted.
    static func recovery(
        name: String, size: Int64, manifest: [TailnetInboxFile], inbox: [TailnetInboxFile]
    ) -> Recovery {
        if inbox.contains(where: { same($0.name, name) }) { return .delete }
        return manifest.contains { same($0.name, name) && $0.size == size } ? .publish : .setAside
    }

    /// True when a `wrote … (<n> bytes)` line of the CLI names the file at `path` with this size.
    static func confirms(_ line: String, path: String, size: Int64) -> Bool {
        let start = line.index(line.startIndex, offsetBy: wrotePrefix.count, limitedBy: line.endIndex) ?? line.endIndex
        guard line.hasPrefix(wrotePrefix), line.hasSuffix(wroteSuffix),
              let open = line.range(of: " (", options: .backwards), open.lowerBound >= start,
              Int64(line[open.upperBound...].dropLast(wroteSuffix.count)) == size
        else { return false }
        let subject = line[start..<open.lowerBound]
        return subject.hasSuffix(" as " + path) || subject == URL(filePath: path).lastPathComponent
    }

    /// True when `pgrep -fl` lists a `tailscale file get` that does not write into this app's staging.
    static func hasOtherReader(listing: String, staging: String) -> Bool {
        listing.split(whereSeparator: \.isNewline).contains { !$0.contains(staging) }
    }

    /// String equality ignores how a name is composed; the daemon and the disk do not.
    private static func same(_ one: String, _ other: String) -> Bool { one.utf8.elementsEqual(other.utf8) }
}
