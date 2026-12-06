import CryptoKit
import Foundation

/// A `.torrent` file checked the way aria2c will read it, with the info hash that names it.
nonisolated struct TorrentMetainfo: Equatable, Sendable {
    static let maxBytes = 16 * 1024 * 1024

    /// BEP 19 and BEP 17 web seeds, which an engine would fetch itself, outside the address guard.
    static let webSeedKeys = [Data("url-list".utf8), Data("httpseeds".utf8)]
    static let announceKey = Data("announce".utf8)
    static let announceListKey = Data("announce-list".utf8)

    let infoHash: String
    let name: String
    let data: Data
    private let entries: [TorrentBencode.Entry]
    private let announce: String?
    /// BEP 12 tiers, holding only what is text: an engine reads nothing else as a tracker.
    private let tiers: [[String]]

    init?(data: Data) {
        guard data.count <= Self.maxBytes, let parsed = try? TorrentBencode.parse(data),
              let range = parsed.info, case .dictionary = parsed.value["info"] else { return nil }
        infoHash = Insecure.SHA1.hash(data: data.subdata(in: range)).map { String(format: "%02x", $0) }.joined()
        name = parsed.value["info"]?["name.utf-8"]?.text ?? parsed.value["info"]?["name"]?.text ?? infoHash
        self.data = data
        entries = parsed.entries
        announce = parsed.value["announce"]?.text
        tiers = parsed.value["announce-list"]?.items?.map { $0.items?.compactMap(\.text) ?? [] } ?? []
    }

    /// What an engine is handed; every entry kept is copied byte for byte, so the info hash holds.
    func source(keepingWebSeeds: Bool, tracker allows: (String) -> Bool) -> Data {
        let kept = tiers.map { $0.filter(allows) }.filter { !$0.isEmpty }
        return entries.reduce(into: Data("d".utf8)) { result, entry in
            switch entry.key {
            case Self.announceKey:
                guard let announce, allows(announce) else { return }
            case Self.announceListKey:
                guard !kept.isEmpty else { return }
                let tiers = kept.map { "l" + $0.map { "\($0.utf8.count):\($0)" }.joined() + "e" }.joined()
                return result.append(Data("13:announce-listl\(tiers)e".utf8))
            case let key where Self.webSeedKeys.contains(key):
                guard keepingWebSeeds else { return }
            default:
                break
            }
            result.append(data.subdata(in: entry.range))
        } + Data("e".utf8)
    }
}

/// A tracker address read strictly, so that no engine's own parser finds another host in it.
nonisolated enum TorrentTracker {
    static let schemes: Set<String> = ["http", "https", "udp"]

    /// The host of a plain `scheme://host[:port]` address on a port from 1 to 65535, else nil.
    static func host(of address: String) -> String? {
        let shape = /([A-Za-z]+):\/\/(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.\-]+)(?::([0-9]{1,5}))?(?:[\/?#].*)?/
        guard let match = address.wholeMatch(of: shape.matchingSemantics(.unicodeScalar)),
              schemes.contains(match.1.lowercased()),
              match.3.map({ (1...65_535).contains(Int($0) ?? 0) }) ?? true else { return nil }
        return String(match.2)
    }
}

/// A magnet link's BitTorrent info hash as 40 lowercase hex digits, and its display name if any.
nonisolated struct TorrentMagnet: Equatable, Sendable {
    /// Web seed, exact source and acceptable source: each a web address an engine would fetch.
    static let webSourceNames: Set<String> = ["ws", "xs", "as"]

    let link: String
    let infoHash: String
    let name: String?

    init?(_ link: String) {
        guard let components = URLComponents(string: link), components.scheme?.lowercased() == "magnet",
              let items = components.queryItems else { return nil }
        let prefix = "urn:btih:"
        let topics = items.lazy.filter { $0.name == "xt" }.compactMap(\.value)
        guard let topic = topics.first(where: { $0.lowercased().hasPrefix(prefix) }),
              let hash = Self.hex(String(topic.dropFirst(prefix.count))) else { return nil }
        self.link = link
        infoHash = hash
        let name = items.first { $0.name == "dn" }?.value?.replacingOccurrences(of: "+", with: " ")
        self.name = name?.isEmpty == false ? name : nil
    }

    /// What an engine is handed: `ws.1` and `tr.1` count as `ws` and `tr`; the rest stays as written.
    func source(keepingWebSources: Bool, tracker allows: (String) -> Bool) -> String {
        guard let mark = link.firstIndex(of: "?") else { return link }
        let kept = link[link.index(after: mark)...].split(separator: "&").filter { item in
            let name = item.prefix { $0 != "=" }
            let plain = (name.removingPercentEncoding ?? String(name)).lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            switch plain.prefix(while: { $0 != "." }) {
            case "tr": return item.dropFirst(name.count + 1).removingPercentEncoding.map(allows) ?? false
            case let key where Self.webSourceNames.contains(String(key)): return keepingWebSources
            default: return true
            }
        }
        return link[...mark] + kept.joined(separator: "&")
    }

    /// Accepts the 40-digit hex form and the 32-character base32 form, which carry the same 20 bytes.
    private static func hex(_ value: String) -> String? {
        if value.count == 40, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return value.lowercased() }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        guard value.count == 32 else { return nil }
        var bits = 0
        var buffer = 0
        var bytes: [UInt8] = []
        for character in value.uppercased() {
            guard let digit = alphabet.firstIndex(of: character) else { return nil }
            buffer = buffer << 5 | digit
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> bits))
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
