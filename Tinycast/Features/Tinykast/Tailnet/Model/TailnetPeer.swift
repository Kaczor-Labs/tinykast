import Foundation

/// One device Taildrop can send to right now, as the picker lists it.
struct TailnetPeer: Sendable, Equatable, Identifiable {
    /// The daemon's stable node id.
    let id: String
    /// The first label of the device's DNS name, which is unique where a host name is not.
    let name: String
    let os: String
    /// The first IPv4 address, else the first IPv6 one, as the daemon wrote it.
    let address: String
    /// No direct path right now, so the transfer goes through a relay.
    let isRelayed: Bool

    /// Symbols the app already draws; an OS it has none for gets the generic one.
    var symbol: String {
        switch os.lowercased() {
        case "macos": "laptopcomputer"
        case "ios": "iphone"
        case "linux": "server.rack"
        case "windows": "desktopcomputer"
        default: "network"
        }
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || os.localizedCaseInsensitiveContains(query)
    }
}

/// What `tailscale status --json` says: whether the daemon runs, and who may receive a file.
struct TailnetPeerList: Sendable, Equatable {
    static let running = "Running"

    let backendState: String
    /// Eligible devices only, by name.
    let peers: [TailnetPeer]

    var isRunning: Bool { backendState == Self.running }

    init(backendState: String, peers: [TailnetPeer]) {
        self.backendState = backendState
        self.peers = peers
    }

    /// The saved default device while it can receive; nil sends the user to the picker.
    func defaultPeer(id: String?) -> TailnetPeer? {
        guard let id, !id.isEmpty else { return nil }
        return peers.first { $0.id == id }
    }

    init(status data: Data) throws {
        let status = try JSONDecoder().decode(Status.self, from: data)
        backendState = status.backendState ?? ""
        let owner = status.own?.userID
        peers = (status.peer ?? [:]).values
            .compactMap { Self.peer($0, owner: owner) }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    /// Stricter than the daemon's verdict on purpose: the same user's untagged, unshared devices.
    private static func peer(_ node: Node, owner: Int64?) -> TailnetPeer? {
        guard node.taildropTarget == Node.available, let owner, node.userID == owner,
              (node.tags ?? []).isEmpty, node.shareeNode != true,
              let id = node.id, !id.isEmpty,
              let address = address(node.addresses ?? [])
        else { return nil }
        let label = (node.dnsName ?? "").split(separator: ".").first.map(String.init) ?? ""
        let name = label.isEmpty ? (node.hostName ?? "") : label
        guard !name.isEmpty else { return nil }
        return TailnetPeer(
            id: id, name: name, os: node.os ?? "", address: address, isRelayed: (node.currentAddress ?? "").isEmpty)
    }

    private static func address(_ addresses: [String]) -> String? {
        let usable = addresses.filter { TailnetArguments.target($0) != nil }
        return usable.first { !$0.contains(":") } ?? usable.first
    }

    private struct Status: Decodable {
        let backendState: String?
        let own: Node?
        let peer: [String: Node]?

        enum CodingKeys: String, CodingKey {
            case backendState = "BackendState"
            case own = "Self"
            case peer = "Peer"
        }
    }

    private struct Node: Decodable {
        /// `TaildropTargetAvailable` in the daemon's status.
        static let available = 1

        let id: String?
        let hostName: String?
        let dnsName: String?
        let os: String?
        let userID: Int64?
        let addresses: [String]?
        let currentAddress: String?
        let taildropTarget: Int?
        let tags: [String]?
        let shareeNode: Bool?

        enum CodingKeys: String, CodingKey {
            case id = "ID"
            case hostName = "HostName"
            case dnsName = "DNSName"
            case os = "OS"
            case userID = "UserID"
            case addresses = "TailscaleIPs"
            case currentAddress = "CurAddr"
            case taildropTarget = "TaildropTarget"
            case tags = "Tags"
            case shareeNode = "ShareeNode"
        }
    }
}
