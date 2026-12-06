import Foundation
import Network
import Testing
import WebKit

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadsWebTests {
    @Test(arguments: [
        "http://127.0.0.1/", "http://127.0.0.1:8080/", "http://localhost/", "http://[::1]/",
        "http://\(DownloadsTestSupport.ipv4(10, 0, 0, 5))/", "http://\(DownloadsTestSupport.ipv4(192, 168, 1, 1))/",
        "http://\(DownloadsTestSupport.ipv4(172, 16, 0, 1))/", "http://\(DownloadsTestSupport.ipv4(100, 64, 0, 1))/",
        "http://169.254.169.254/latest/meta-data/", "http://printer.local/", "http://intranet/", "http://2130706433/",
        "http://0x7f.0.0.1/", "http://0177.0.0.1/", "http://[::ffff:127.0.0.1]/", "http://[fe80::1]/",
        "http://[fd00::1]/", "http://user:pass\u{40}example.com/", "https://example.com:8443/", "ftp://example.com/",
        "file:///etc/passwd"
    ])
    func aPrivateOrMalformedAddressIsRefused(_ link: String) throws {
        let url = try #require(URL(string: link))
        #expect(throws: PublicWebAddress.Refusal.self) { try PublicWebAddress.validate(url) }
    }

    @Test(arguments: [
        "https://example.com/article", "http://93.184.216.34/", "https://[2606:4700::1111]/",
        "https://example.com:443/"
    ])
    func aPublicAddressPasses(_ link: String) throws {
        let url = try #require(URL(string: link))
        #expect(throws: Never.self) { try PublicWebAddress.validate(url) }
    }

    @Test func aPublicNameThatResolvesToAPrivateAddressIsRefused() async throws {
        await #expect(throws: PublicWebAddress.Refusal.privateAddress) {
            try await PublicWebAddress.resolve("example.com", port: 443) { _, _ in
                ["93.184.216.34", DownloadsTestSupport.ipv4(10, 0, 0, 7)]
            }
        }
        await #expect(throws: PublicWebAddress.Refusal.resolutionFailed) {
            try await PublicWebAddress.resolve("example.com", port: 443) { _, _ in [] }
        }
        let addresses = try await PublicWebAddress.resolve("example.com", port: 443) { _, _ in ["93.184.216.34"] }
        #expect(addresses == ["93.184.216.34"])
    }

    @Test func aTrackersNameThatResolvesToAPrivateAddressIsRefusedOnAnyPort() async throws {
        let lan = DownloadsTestSupport.ipv4(192, 168, 1, 1)
        await #expect(throws: PublicWebAddress.Refusal.privateAddress) {
            try await PublicWebAddress.resolve("tracker.example", port: 6969, anyPort: true) { _, _ in
                ["93.184.216.34", lan]
            }
        }
        await #expect(throws: PublicWebAddress.Refusal.invalidURL) {
            try await PublicWebAddress.resolve("tracker.example", port: 6969) { _, _ in ["93.184.216.34"] }
        }
        let open = try await PublicWebAddress.resolve("tracker.example", port: 6969, anyPort: true) { _, _ in
            ["93.184.216.34"]
        }
        #expect(open == ["93.184.216.34"])
    }

    /// What the proxy answers to one request head: empty when it only hangs up, the error when unreachable.
    private static func answer(on port: Int, to head: String) async -> String {
        let connection = NWConnection(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port)) ?? .any, using: .tcp)
        defer { connection.cancel() }
        let replies = AsyncStream<String>.makeStream()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
            case .waiting(let error), .failed(let error): replies.continuation.yield("unreachable: \(error)")
            default: break
            }
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { data, _, _, _ in
            replies.continuation.yield(String(decoding: data ?? Data(), as: UTF8.self))
        }
        connection.start(queue: DispatchQueue(label: "tinykast.tests.connect"))
        for await reply in replies.stream { return reply }
        return ""
    }

    @Test func theEnginesProxyRefusesATrackerThatResolvesToAPrivateAddress() async throws {
        let proxy = try PublicWebProxy { host, port in
            try await PublicWebAddress.resolve(host, port: port, anyPort: true) { _, _ in
                [DownloadsTestSupport.ipv4(10, 0, 0, 7)]
            }
        }
        defer { proxy.stop() }
        let endpoint = try await proxy.startHTTP()
        let head = "CONNECT tracker.example:6969 HTTP/1.1\r\nHost: tracker.example:6969\r\nProxy-Authorization: Basic "
        let token = Data("\(endpoint.username):\(endpoint.password)".utf8).base64EncodedString()

        #expect(await Self.answer(on: endpoint.port, to: head + "bm9wZTpub3Bl\r\n\r\n").isEmpty)
        #expect(proxy.refusal == nil)
        #expect(await Self.answer(on: endpoint.port, to: head + token + "\r\n\r\n").hasPrefix("HTTP/1.1 403 "))
        #expect(proxy.refusal == .privateAddress)
    }

    @Test func extractionRunsNoPageScriptAndAScriptThatNeverAnswersEndsAtTheDeadlineOrCancel() async throws {
        let proxy = try PublicWebProxy { _, _ in [] }
        defer { proxy.stop() }
        let configuration = try await WebpageWebViewConfiguration.make(proxy: try await proxy.start())
        #expect(!configuration.defaultWebpagePreferences.allowsContentJavaScript)

        let view = WKWebView()
        #expect(try await WebpageExtractor.evaluate("return 'ready'", in: view, until: .now + .seconds(30)) == "ready")
        let never = "return (window.pending ??= new Promise(() => {}))"
        let late = await #expect(throws: WebpageExtractor.Failure.self) {
            try await WebpageExtractor.evaluate(never, in: view, until: .now)
        }
        #expect(late?.errorDescription == WebpageExtractor.Failure.timedOut.errorDescription)
        let cancelled = Task { try await WebpageExtractor.evaluate(never, in: view, until: .now + .seconds(3600)) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func aWebpageJobForALoopbackAddressNeverRuns() async throws {
        let world = try DownloadsWorld("web")
        let job = DownloadJob(
            id: "1", kind: WebpageRunner.kind, source: "http://127.0.0.1/admin", title: "admin",
            created: world.clock.now)
        let context = DownloadRunContext(destination: world.downloads, tools: world.tools)

        await #expect(throws: PublicWebAddress.Refusal.privateAddress) {
            try await WebpageRunner().run(job, context: context)
        }
        #expect(!FileManager.default.fileExists(atPath: world.downloads.path))
    }

    @Test func htmlBecomesMarkdownWithAbsoluteLinksAndNoScripts() throws {
        let base = try #require(URL(string: "https://example.com/blog/post"))
        let html = """
            <h2>Title</h2><p>Hello <a href="/about">about</a> <strong>bold</strong></p>
            <script>alert(1)</script><ul><li>one</li><li>two</li></ul>
            """

        #expect(
            HTMLMarkdown.convert(html, baseURL: base)
                == "## Title\n\nHello [about](<https://example.com/about>) **bold**\n\n- one\n- two")
    }

    @Test func pdfTextIsEscapedSoItStaysProse() {
        #expect(PDFPage.inert("# Not a heading") == "\\# Not a heading")
        #expect(PDFPage.inert("1. Not a list") == "1\\. Not a list")
        #expect(PDFPage.inert("- dash") == "\\- dash")
        #expect(PDFPage.inert("[link](https://example.com) <b>") == "\\[link\\](https://example.com) \\<b\\>")
        #expect(
            PDFPage.markdown(pages: ["First  line\nsecond line\n\nNew paragraph", "   ", "Page two"])
                == "First line\nsecond line\n\nNew paragraph\n\nPage two")
    }

    @Test func aPDFIsToldByItsTypeAndItsFirstBytes() {
        #expect(PDFPage.isPDF("application/pdf"))
        #expect(PDFPage.isPDF("Application/PDF; qs=0.9"))
        #expect(!PDFPage.isPDF("text/html"))
        #expect(!PDFPage.isPDF(nil))
        #expect(PDFPage.hasSignature(Data("%PDF-1.7\n".utf8)))
        #expect(!PDFPage.hasSignature(Data("<html>".utf8)))
    }

    @Test func aLinkedPDFIsSavedAsMarkdownThroughPDFKit() async throws {
        let world = try DownloadsWorld("web")
        let data = try DownloadsTestSupport.pdf(
            pages: [["Quarterly Report", "Revenue grew 12 percent."], ["# Appendix"]], title: "Quarterly Report")
        let source = try #require(URL(string: "https://example.com/files/report.pdf"))

        let saved = try await WebpageSaver(destination: world.downloads)
            .save(source, saved: world.clock.now, timeZone: .gmt) { _ in .pdf(data) }

        let text = try String(contentsOf: saved, encoding: .utf8)
        #expect(saved.lastPathComponent == "example.com - Quarterly Report.md")
        #expect(text.hasPrefix("---\ntitle: \"Quarterly Report\"\nauthor: \"example.com\"\n"))
        #expect(text.contains("source: \"https://example.com/files/report.pdf\"\nsaved: 2023-11-14\n"))
        #expect(text.contains("Revenue grew 12 percent."))
        #expect(text.contains("\\# Appendix"))
    }

    @Test func aPDFWithNoTextSavesNothing() async throws {
        let world = try DownloadsWorld("web")
        let source = try #require(URL(string: "https://example.com/scan.pdf"))
        let scan = try DownloadsTestSupport.pdf(pages: [[]])

        for data in [scan, Data("%PDF-not really".utf8)] {
            await #expect(throws: WebpageExtractor.Failure.self) {
                try await WebpageSaver(destination: world.downloads).save(source) { _ in .pdf(data) }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: world.downloads.path))
    }

    @Test func anArticleIsWrittenOnceUnderANameThatNeverReplacesAFile() async throws {
        let world = try DownloadsWorld("web")
        let source = try #require(URL(string: "https://example.com/blog/post"))
        let article = WebpageArticle(
            title: "Field Notes", author: "Sam", published: "2024-03-02T10:00:00Z", source: source, baseURL: source,
            html: "<p>Rain &amp; wind.</p>")
        let saver = WebpageSaver(destination: world.downloads)

        let first = try await saver.save(source, saved: world.clock.now, timeZone: .gmt) { _ in .article(article) }
        let second = try await saver.save(source, saved: world.clock.now, timeZone: .gmt) { _ in .article(article) }

        #expect(first.lastPathComponent == "Sam - Field Notes.md")
        #expect(second.lastPathComponent == "Sam - Field Notes (2).md")
        #expect(
            try String(contentsOf: first, encoding: .utf8) == """
                ---
                title: "Field Notes"
                author: "Sam"
                source: "https://example.com/blog/post"
                published: 2024-03-02
                saved: 2023-11-14
                type: article
                ---

                # Field Notes

                Rain & wind.

                """)
        let left = try FileManager.default.contentsOfDirectory(atPath: world.downloads.path)
        #expect(left.sorted() == ["Sam - Field Notes (2).md", "Sam - Field Notes.md"])
    }

    /// Blocks the main actor until `done`; an async test body may not wait on a semaphore itself.
    private static func hold(until done: DispatchSemaphore, for limit: DispatchTimeInterval) -> DispatchTimeoutResult {
        done.wait(timeout: .now() + limit)
    }

    @Test func theProxyRefusesAPrivateHostWhileTheMainActorIsBusy() async throws {
        let proxy = try PublicWebProxy { host, port in
            try await PublicWebAddress.resolve(host, port: port) { _, _ in [DownloadsTestSupport.ipv4(10, 0, 0, 7)] }
        }
        defer { proxy.stop() }
        let session = URLSession(configuration: WebpageExtractor.session(proxy: try await proxy.start()))
        defer { session.invalidateAndCancel() }
        let answered = DispatchSemaphore(value: 0)
        session.dataTask(with: try #require(URL(string: "https://example.com/"))) { _, _, _ in answered.signal() }.resume()

        #expect(Self.hold(until: answered, for: .seconds(5)) == .success)
        #expect(proxy.refusal == .privateAddress)
    }
}
