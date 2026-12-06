// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint b3aaf37b's screen text service: text and codes, apart or together.

import Foundation

/// What a text capture looks for; a code beside a paragraph must never replace the paragraph.
enum CaptureTextRead: Equatable, Sendable {
    /// The Capture Text command: recognised text only.
    case text
    /// The Scan QR Code command: codes only, and no text recognition runs at all.
    case code
    /// Text capture picked inside the tool chooser: a code wins over the text around it.
    case combined

    enum Failure: Error, Equatable { case noText, noCode }

    var recognisesText: Bool { self != .code }
    var detectsCodes: Bool { self != .text }

    init(tool: CaptureTool, fromChooser: Bool) {
        self = tool == .code ? .code : fromChooser ? .combined : .text
    }

    /// With Scan QR Code off nothing looks for a code, however the tool was picked.
    func allowing(codes: Bool) -> CaptureTextRead { self == .combined && !codes ? .text : self }

    /// The string that reaches the clipboard, from whatever this read was allowed to find.
    func value(text: String?, codes: [String]) throws(Failure) -> String {
        let payloads = codes.filter { !$0.allSatisfy(\.isWhitespace) }
        switch self {
        case .text:
            guard let text else { throw .noText }
            return text
        case .code:
            guard !payloads.isEmpty else { throw .noCode }
            return payloads.joined(separator: "\n")
        case .combined:
            if !payloads.isEmpty { return payloads.joined(separator: "\n") }
            guard let text else { throw .noText }
            return text
        }
    }
}

/// The card shown after text or a code was copied: the value, and Open when it is one web address.
struct CaptureCopiedValue: Equatable, Sendable {
    static let dwell: TimeInterval = 5
    static let maxWidth: CGFloat = 360
    static let maxTextHeight: CGFloat = 84

    let value: String

    /// Only a whole value that is one http or https address: a sentence with a link opens nothing.
    var link: URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }
}
