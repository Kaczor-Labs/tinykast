import Foundation
import PDFKit

/// PDFKit's reading of a document: its own title and author, and each page's text.
nonisolated enum PDFText {
    struct Document: Sendable {
        var title: String?
        var author: String?
        var pages: [String]
    }

    static let maxPages = 2_000

    static func read(_ data: Data) -> Document? { PDFDocument(data: data).flatMap(read) }

    static func read(at url: URL) -> Document? { PDFDocument(url: url).flatMap(read) }

    /// Nil for a locked document, which has no text to hand over.
    private static func read(_ document: PDFDocument) -> Document? {
        guard !document.isLocked else { return nil }
        let attributes = document.documentAttributes
        return Document(
            title: attributes?[PDFDocumentAttribute.titleAttribute] as? String,
            author: attributes?[PDFDocumentAttribute.authorAttribute] as? String,
            pages: (0..<min(document.pageCount, maxPages)).map { document.page(at: $0)?.string ?? "" })
    }
}
