import Foundation

/// `bw list items` JSON into summaries; secret fields are never decoded, so never held as strings.
enum BitwardenItemDecoder {
    struct Failed: Error {}

    static func summaries(from data: Data) throws -> [BitwardenItemSummary] {
        do {
            return try JSONDecoder().decode([Item].self, from: data).compactMap(\.summary)
        } catch {
            throw Failed()
        }
    }

    /// The URI's host, lowercased and without `www.`; a bare `example.com` counts as a host too.
    static func host(of uri: String) -> String? {
        let trimmed = uri.trimmingCharacters(in: .whitespaces)
        let parsed = URLComponents(string: trimmed)?.host ?? URLComponents(string: "https://" + trimmed)?.host
        guard var host = parsed?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private struct Item: Decodable {
        let summary: BitwardenItemSummary?

        private enum Keys: String, CodingKey { case id, type, name, favorite, reprompt, login, deletedDate }
        private enum LoginKeys: String, CodingKey { case username, uris, totp }
        private struct URIEntry: Decodable { let uri: String? }

        init(from decoder: any Decoder) throws {
            let item = try decoder.container(keyedBy: Keys.self)
            guard let raw = try item.decodeIfPresent(String.self, forKey: .id),
                  let uuid = UUID(uuidString: raw),
                  try item.decodeIfPresent(Int.self, forKey: .type) == BitwardenItemSummary.Kind.login.rawValue,
                  try !item.contains(.deletedDate) || item.decodeNil(forKey: .deletedDate),
                  item.contains(.login), try !item.decodeNil(forKey: .login)
            else {
                summary = nil
                return
            }
            let login = try item.nestedContainer(keyedBy: LoginKeys.self, forKey: .login)
            // `decodeNil` tells a seed is there without decoding it into a string.
            let hasTotp = login.contains(.totp) ? try !login.decodeNil(forKey: .totp) : false
            let uris = try login.decodeIfPresent([URIEntry].self, forKey: .uris) ?? []
            var hosts: [String] = []
            for host in uris.compactMap({ $0.uri.flatMap(BitwardenItemDecoder.host(of:)) }) where !hosts.contains(host) {
                hosts.append(host)
            }
            let username = try login.decodeIfPresent(String.self, forKey: .username)
            summary = BitwardenItemSummary(
                id: uuid.uuidString.lowercased(), type: .login,
                name: try item.decodeIfPresent(String.self, forKey: .name) ?? "",
                username: username?.isEmpty == false ? username : nil, uriHosts: hosts,
                favorite: try item.decodeIfPresent(Bool.self, forKey: .favorite) ?? false,
                hasTotp: hasTotp, reprompt: (try item.decodeIfPresent(Int.self, forKey: .reprompt) ?? 0) != 0)
        }
    }
}

/// The short answers of `bw`: a session key from `unlock --raw`, a login state from `status`.
enum BitwardenReply {
    /// A key is base64 and short; anything else is treated as a failed unlock, never stored.
    static func session(from data: Data) -> String? {
        guard data.count <= 1024 else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard (16...512).contains(key.count), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+/=".contains($0)) })
        else { return nil }
        return key
    }

    /// Reads only the `status` field: the answer also names the account and server, never kept.
    static func loginError(fromStatus data: Data) -> BitwardenErrorCode? {
        struct Status: Decodable { let status: String }
        guard let status = try? JSONDecoder().decode(Status.self, from: data).status else { return .decodeFailed }
        switch status {
        case "locked", "unlocked": return nil
        case "unauthenticated": return .notLoggedIn
        default: return .decodeFailed
        }
    }
}
