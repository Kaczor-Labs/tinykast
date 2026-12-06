import CoreGraphics
import Foundation
import Vision

/// On-device text recognition of one image, in memory only.
enum ScreenTextRecognizer {
    /// Vision reads a picture this wide as well as a larger one, and far sooner.
    static let longestSide = 4096

    @concurrent
    static func lines(in image: CGImage, preferredLanguages: [String]) async throws -> [ScreenTextLine] {
        let bounded = bounded(image)
        let accurate = try await lines(in: bounded, level: .accurate, preferredLanguages: preferredLanguages)
        guard accurate.isEmpty else { return accurate }
        // The fast model reads some small or stylised text the accurate one gives up on.
        return try await lines(in: bounded, level: .fast, preferredLanguages: preferredLanguages)
    }

    private static func lines(
        in image: CGImage, level: RecognizeTextRequest.RecognitionLevel, preferredLanguages: [String]
    ) async throws -> [ScreenTextLine] {
        var request = RecognizeTextRequest()
        configure(&request, preferredLanguages: preferredLanguages, supported: request.supportedRecognitionLanguages)
        request.recognitionLevel = level
        let observations = try await request.perform(on: image)
        try Task.checkCancellation()
        return observations.compactMap { observation in
            observation.topCandidates(1).first.map {
                ScreenTextLine(text: $0.string, box: observation.boundingBox.cgRect)
            }
        }
    }

    /// The picture scaled down to `longestSide`, or itself when it is already small enough.
    static func bounded(_ image: CGImage) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > longestSide else { return image }
        let fit = Double(longestSide) / Double(longest)
        let (width, height) = (max(1, Int(Double(image.width) * fit)), max(1, Int(Double(image.height) * fit)))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Detection stays on so a third language still reads; the user's languages are only hints.
    static func configure(_ request: inout RecognizeTextRequest, preferredLanguages: [String],
                          supported: [Locale.Language]) {
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let languages = languages(preferredLanguages, supported: supported)
        if !languages.isEmpty { request.recognitionLanguages = languages }
    }

    /// Each preferred language Vision reads, in the user's order, matched by language code.
    private static func languages(_ preferred: [String], supported: [Locale.Language]) -> [Locale.Language] {
        var result: [Locale.Language] = []
        for identifier in preferred {
            let code = Locale.Language(identifier: identifier).languageCode
            if let match = supported.first(where: { $0.languageCode == code }), !result.contains(match) {
                result.append(match)
            }
        }
        return result
    }
}
