import Foundation

/// The command line of the one aria2c child a torrent session runs.
nonisolated struct Aria2Arguments: Equatable, Sendable {
    var port: Int
    var secret: String
    var stateDirectory: URL
    var downloads: URL
    var parent: Int32
    var proxy: Proxy
    /// Appended last, so a later option (Wi-Fi and iPhone bonding) can add its own flags.
    var extra: [String] = []

    /// The secret travels in a 0600 file rather than argv, where any local process could read it.
    var configuration: URL { stateDirectory.appending(path: "session.conf") }
    var configurationText: String {
        """
        rpc-secret=\(secret)
        all-proxy=http://127.0.0.1:\(proxy.port)
        all-proxy-user=\(proxy.username)
        all-proxy-passwd=\(proxy.password)
        proxy-method=tunnel

        """
    }

    /// What aria2c prints once its RPC port listens; `--disable-ipv6` leaves the IPv4 line only.
    static func listeningLine(port: Int) -> String { "RPC: listening on TCP port \(port)" }

    var arguments: [String] {
        [
            // Notices only, without colour or readouts: the line that says the RPC port listens is the readiness signal.
            "--conf-path=\(configuration.path)", "--daemon=false", "--console-log-level=notice", "--enable-color=false",
            "--summary-interval=0", "--show-console-readout=false", "--enable-rpc=true",
            "--rpc-listen-port=\(port)", "--rpc-listen-all=false",
            "--rpc-allow-origin-all=false", "--rpc-max-request-size=32M", "--disable-ipv6=true",
            "--stop-with-process=\(parent)",
            "--dir=\(downloads.path)", "--bt-max-peers=200", "--max-connection-per-server=16", "--split=16",
            "--max-concurrent-downloads=16", "--file-allocation=none", "--continue=true",
            "--allow-overwrite=false", "--auto-file-renaming=false", "--check-integrity=true",
            "--follow-torrent=mem", "--bt-save-metadata=false", "--enable-dht=true",
            "--dht-entry-point=dht.transmissionbt.com:6881",
            "--dht-file-path=\(stateDirectory.appending(path: "dht.dat").path)",
        ] + extra
    }

    /// The loopback proxy every HTTP connection of the engine goes through, a tracker's redirect too.
    struct Proxy: Equatable, Sendable {
        var port: Int
        var username: String
        var password: String
    }

    /// aria2c reads these itself, and any one of them takes its requests around the proxy.
    static let proxyVariables: Set<String> = ["http_proxy", "https_proxy", "ftp_proxy", "all_proxy", "no_proxy"]

    static func environment(_ inherited: [String: String]) -> [String: String] {
        inherited.filter { !proxyVariables.contains($0.key.lowercased()) }
    }

    /// Per-download options: without keep-sharing a finished torrent stops seeding at once.
    static func options(keepSharing: Bool) -> [String: String] {
        keepSharing ? ["seed-ratio": "1.0"] : ["seed-time": "0"]
    }

    /// aria2c resumes into any file already at its path, so each torrent gets its own folder.
    static func folder(in downloads: URL, infoHash: String) -> URL {
        let name = String(infoHash.filter { $0.isASCII && $0.isHexDigit }.prefix(8))
        return downloads.appending(path: "Torrent \(name)", directoryHint: .isDirectory)
    }
}
