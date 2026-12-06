import Foundation
import Network
import WebKit

@MainActor
final class WebpageExtractor: NSObject, WKNavigationDelegate {
    enum Page {
        case article(WebpageArticle)
        /// A linked PDF's own bytes, fetched through the same proxy the page load used.
        case pdf(Data)
    }

    enum Failure: LocalizedError {
        case inUse, unavailable(Int), unsupportedContent, blocked, noContent, tooLarge, timedOut, renderFailed

        var errorDescription: String? {
            switch self {
            case .inUse: String(localized: "A webpage is already being saved.", table: "Tinykast")
            case .unavailable(let status):
                String(localized: "The webpage returned HTTP status \(status).", table: "Tinykast")
            case .unsupportedContent: String(localized: "This URL does not contain an HTML webpage.", table: "Tinykast")
            case .blocked: String(localized: "The webpage requires sign-in or a bot check.", table: "Tinykast")
            case .noContent: String(localized: "The webpage contains no readable article.", table: "Tinykast")
            case .tooLarge: String(localized: "The webpage is too large to save.", table: "Tinykast")
            case .timedOut: String(localized: "The webpage took too long to load.", table: "Tinykast")
            case .renderFailed: String(localized: "The webpage could not be rendered.", table: "Tinykast")
            }
        }
    }

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<HTTPURLResponse?, any Error>?
    private var operationID: UUID?
    private var loaded = false
    private let lookup: PublicWebAddress.Lookup

    init(lookup: @escaping PublicWebAddress.Lookup = PublicWebAddress.lookup) {
        self.lookup = lookup
    }

    func extract(_ source: URL) async throws -> Page {
        guard operationID == nil else { throw Failure.inUse }
        try PublicWebAddress.validate(source)
        try Task.checkCancellation()
        let id = UUID()
        operationID = id
        let proxy: PublicWebProxy
        do {
            proxy = try PublicWebProxy { [lookup] in try await PublicWebAddress.resolve($0, port: $1, lookup: lookup) }
        } catch { operationID = nil; throw error }
        defer {
            webView?.stopLoading()
            webView?.navigationDelegate = nil
            webView?.loadHTMLString("", baseURL: nil)
            webView = nil
            proxy.stop()
            operationID = nil
            loaded = false
        }
        return try await withTaskCancellationHandler {
            let proxyConfiguration = try await proxy.start()
            let configuration = try await WebpageWebViewConfiguration.make(proxy: proxyConfiguration)
            try Task.checkCancellation()
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 2200), configuration: configuration)
            view.navigationDelegate = self
            webView = view
            let deadline = ContinuousClock.now + .seconds(60)
            let timeout = Task { [weak self] in
                do { try await Task.sleep(until: deadline) } catch { return }
                self?.finish(.failure(Failure.timedOut))
                view.stopLoading()
            }
            defer { timeout.cancel() }
            let nonHTML: HTTPURLResponse?
            do {
                nonHTML = try await withCheckedThrowingContinuation { pending in
                    continuation = pending
                    view.load(URLRequest(url: source, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60))
                }
            } catch {
                try Task.checkCancellation()
                if case Failure.renderFailed = error, let refusal = proxy.refusal { throw refusal }
                throw error
            }
            try Task.checkCancellation()
            if let nonHTML {
                view.stopLoading()
                let pdf = try await Self.pdfURL(nonHTML) {
                    try await Self.hasPDFSignature($0, proxy: proxyConfiguration)
                }
                return .pdf(try await Self.fetchPDF(pdf, configuration: Self.session(proxy: proxyConfiguration)))
            }
            try await Task.sleep(for: .milliseconds(750))
            let value = try await Self.evaluate(WebpageExtraction.script, in: view, until: deadline)
            try Task.checkCancellation()
            guard let json = value, let data = json.data(using: .utf8),
                  let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.renderFailed }
            if fields["blocked"] as? Bool == true { throw Failure.blocked }
            if fields["tooLarge"] as? Bool == true { throw Failure.tooLarge }
            guard fields["readable"] as? Bool == true,
                  let html = fields["html"] as? String, let title = fields["title"] as? String,
                  let author = fields["author"] as? String else { throw Failure.noContent }
            let baseURL = (fields["baseURL"] as? String).flatMap(URL.init(string:)) ?? view.url ?? source
            let article = WebpageArticle(title: title, author: author, published: fields["published"] as? String,
                                         source: source, baseURL: baseURL, html: html)
            return .article(article)
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.operationID == id else { return }
                self.finish(.failure(CancellationError()))
                self.webView?.stopLoading()
                proxy.stop()
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy {
        guard webView === self.webView, !loaded, let url = navigationAction.request.url else { return .cancel }
        do { try PublicWebAddress.validate(url) } catch {
            if navigationAction.targetFrame?.isMainFrame == true { finish(.failure(error)) }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async
        -> WKNavigationResponsePolicy {
        guard webView === self.webView else { return .cancel }
        guard navigationResponse.isForMainFrame else { return .allow }
        if let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
            finish(.failure(Failure.unavailable(response.statusCode)))
            return .cancel
        }
        if navigationResponse.canShowMIMEType,
           ["text/html", "application/xhtml+xml"].contains(navigationResponse.response.mimeType ?? "") {
            return .allow
        }
        if let response = navigationResponse.response as? HTTPURLResponse {
            finish(.success(response))
        } else {
            finish(.failure(Failure.unsupportedContent))
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard webView === self.webView else { return }
        loaded = true
        finish(.success(nil))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error) {
        guard webView === self.webView else { return }
        finish(.failure(Failure.renderFailed))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?, withError error: any Error) {
        guard webView === self.webView else { return }
        finish(.failure(Failure.renderFailed))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        finish(.failure(Failure.renderFailed))
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }

    /// The script's answer unless the deadline or Cancel comes first; a late reply is dropped.
    static func evaluate(_ script: String, in view: WKWebView, until deadline: ContinuousClock.Instant) async throws
        -> String? {
        let reply = ScriptReply()
        let timeout = Task {
            do { try await Task.sleep(until: deadline) } catch { return }
            reply.resume(.failure(Failure.timedOut))
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { pending in
                reply.install(pending)
                view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { result in
                    reply.resume(result.map { $0 as? String })
                }
            }
        } onCancel: {
            Task { @MainActor in reply.resume(.failure(CancellationError())) }
        }
    }

    /// Resumes its continuation once, whichever of the reply, the deadline and Cancel comes first.
    @MainActor
    private final class ScriptReply {
        private var continuation: CheckedContinuation<String?, any Error>?
        private var result: Result<String?, any Error>?

        func install(_ pending: CheckedContinuation<String?, any Error>) {
            if let result { pending.resume(with: result) } else { continuation = pending }
        }

        func resume(_ outcome: Result<String?, any Error>) {
            guard result == nil else { return }
            result = outcome
            continuation?.resume(with: outcome)
            continuation = nil
        }
    }

    /// The address of the PDF a non-HTML response stands for; anything else is not a page to save.
    static func pdfURL(_ response: HTTPURLResponse, probe: (URL) async throws -> Bool) async throws -> URL {
        guard (200..<300).contains(response.statusCode), let url = response.url else {
            throw Failure.unsupportedContent
        }
        try PublicWebAddress.validate(url)
        if PDFPage.isPDF(response.mimeType) { return url }
        let hasSignature = (try? await probe(url)) == true
        try Task.checkCancellation()
        guard hasSignature else { throw Failure.unsupportedContent }
        return url
    }

    nonisolated static func session(proxy: ProxyConfiguration) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.proxyConfigurations = [proxy]
        configuration.timeoutIntervalForResource = 60
        return configuration
    }

    /// The PDF's bytes through `configuration`: capped, and refused unless they begin as a PDF does.
    @concurrent
    nonisolated static func fetchPDF(
        _ url: URL, configuration: URLSessionConfiguration, limit: Int = PDFPage.maxBytes
    ) async throws -> Data {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 60))
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw Failure.unsupportedContent
        }
        guard response.expectedContentLength <= Int64(limit) else { throw Failure.tooLarge }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw Failure.tooLarge }
            if data.count == PDFPage.signature.count, !PDFPage.hasSignature(data) { throw Failure.unsupportedContent }
        }
        guard PDFPage.hasSignature(data) else { throw Failure.unsupportedContent }
        return data
    }

    private static func hasPDFSignature(_ url: URL, proxy: ProxyConfiguration) async throws -> Bool {
        let configuration = session(proxy: proxy)
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("bytes=0-4", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.statusCode != 206 ||
                  response.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes 0-") == true else {
            return false
        }
        var iterator = bytes.makeAsyncIterator()
        for expected in PDFPage.signature {
            guard try await iterator.next() == expected else { return false }
        }
        return true
    }

    private func finish(_ result: Result<HTTPURLResponse?, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}
