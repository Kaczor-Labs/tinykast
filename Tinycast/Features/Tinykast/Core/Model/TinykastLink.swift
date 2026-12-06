import Foundation

/// The add-on corner of the app's own link scheme: `<scheme>://addons/<path>`.
enum TinykastLink {
    static let host = "addons"

    static func claims(_ url: URL, scheme: String) -> Bool {
        url.scheme?.lowercased() == scheme && url.host(percentEncoded: false)?.lowercased() == host
    }
}
