import Foundation

/// A PDF as a note: what marks one on the wire, and how its pages' text becomes inert Markdown.
nonisolated enum PDFPage {
    static let maxBytes = 64 * 1024 * 1024
    static let signature = Array("%PDF-".utf8)

    static func isPDF(_ contentType: String?) -> Bool {
        contentType?.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespaces).lowercased() == "application/pdf"
    }

    static func hasSignature(_ data: Data) -> Bool { data.starts(with: signature) }

    /// The pages in order, each one's paragraphs kept apart; a page with no text adds nothing.
    static func markdown(pages: [String]) -> String {
        pages.map(block).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The article a linked PDF becomes; nil when it holds no text, as a scan without a text layer does.
    static func article(title: String?, author: String?, pages: [String], source: URL) -> WebpageArticle? {
        let body = markdown(pages: pages)
        guard !body.isEmpty else { return nil }
        let host = source.host(percentEncoded: false) ?? source.lastPathComponent
        let name = named(title) ?? pages.lazy.compactMap(WebpageArticle.headline).first ?? host
        return WebpageArticle(
            title: name, author: named(author) ?? host, published: nil, source: source, baseURL: source, html: "",
            markdownBody: body)
    }

    /// PDF text is prose, never markup: whatever Markdown could act on is escaped.
    static func inert(_ line: String) -> String {
        let escaped = line.reduce(into: "") { output, character in
            if "\\`*_[]<>#|~".contains(character) { output.append("\\") }
            output.append(character)
        }
        if let first = escaped.first, "-+=".contains(first) { return "\\" + escaped }
        guard let number = escaped.prefixMatch(of: /[0-9]{1,9}(?=[.)])/) else { return escaped }
        return number.output + "\\" + escaped[number.range.upperBound...]
    }

    private static func block(_ page: String) -> String {
        var paragraphs: [[String]] = [[]]
        for line in page.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let text = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !text.isEmpty {
                paragraphs[paragraphs.count - 1].append(inert(text))
            } else if paragraphs.last?.isEmpty == false {
                paragraphs.append([])
            }
        }
        return paragraphs.filter { !$0.isEmpty }.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    private static func named(_ value: String?) -> String? {
        let text = value?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return text.isEmpty ? nil : text
    }
}
