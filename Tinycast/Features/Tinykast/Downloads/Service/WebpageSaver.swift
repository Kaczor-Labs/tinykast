import Foundation

struct WebpageSaver: Sendable {
    let destination: URL

    @MainActor
    func save(
        _ source: URL, saved: Date = .now, timeZone: TimeZone = .current,
        extract: (URL) async throws -> WebpageExtractor.Page = { try await WebpageExtractor().extract($0) }
    ) async throws -> URL {
        let article: WebpageArticle
        if let api = XPost.apiURL(source) {
            article = try await XPost.fetch(source, from: api)
        } else {
            switch try await extract(source) {
            case .article(let page): article = page
            case .pdf(let data): article = try await Self.pdf(data, source: source)
            }
        }
        try Task.checkCancellation()
        return try await write(article, saved: saved, timeZone: timeZone)
    }

    @concurrent
    func write(_ article: WebpageArticle, saved: Date, timeZone: TimeZone) async throws -> URL {
        try Task.checkCancellation()
        return try FilePublisher.publish(Data(article.markdown(saved: saved, timeZone: timeZone).utf8), in: destination,
                                     stem: article.filename, suffix: ".md")
    }

    /// A linked PDF read with PDFKit; a scan with no text layer has nothing to save.
    @concurrent
    static func pdf(_ data: Data, source: URL) async throws -> WebpageArticle {
        try Task.checkCancellation()
        guard let document = PDFText.read(data),
              let article = PDFPage.article(
                  title: document.title, author: document.author, pages: document.pages, source: source)
        else { throw WebpageExtractor.Failure.noContent }
        return article
    }
}
