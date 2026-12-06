import Foundation
import Network
import WebKit

@MainActor
enum WebpageWebViewConfiguration {
    private static let scheme = #"^https?://([^/@]+@)?"#
    /// A host WebKit must not load: an IP literal, a single-label name, or a local name.
    static let blockedURLPatterns = [
        scheme + #"\["#,
        scheme + #"[0-9]+(\.[0-9]+)*\.?[:/]"#,
        scheme + #"0x[0-9a-f]+\.?[:/]"#,
        scheme + #"[^/:.]+\.?[:/]"#,
    ] + PublicWebAddress.localSuffixes.map {
        scheme + #"[^/:]+"# + NSRegularExpression.escapedPattern(for: $0) + #"\.?[:/]"#
    } + ["^wss?://"]

    static func make(proxy: ProxyConfiguration) async throws -> WKWebViewConfiguration {
        let rules: [[String: Any]] = blockedURLPatterns.map {
            ["trigger": ["url-filter": $0], "action": ["type": "block"]]
        }
        let data = try JSONSerialization.data(withJSONObject: rules)
        guard let json = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        let contentRules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "WebpagePublicAddresses", encodedContentRuleList: json)
        try Task.checkCancellation()
        let configuration = WKWebViewConfiguration()
        configuration.preferences.inactiveSchedulingPolicy = .none
        // Only the app's own script runs: a page's loop would hang extraction and pin a CPU core.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.websiteDataStore.proxyConfigurations = [proxy]
        guard let contentRules else { throw URLError(.cannotLoadFromNetwork) }
        configuration.userContentController.add(contentRules)
        return configuration
    }
}
