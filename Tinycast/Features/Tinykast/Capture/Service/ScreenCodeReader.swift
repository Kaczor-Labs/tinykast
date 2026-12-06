// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint b3aaf37b's screen text service: codes are read apart from the text.

import CoreGraphics
import Foundation
import Vision

/// Reads QR codes and barcodes from one picture, in memory only; text is another request.
enum ScreenCodeReader {
    @concurrent
    static func payloads(in image: CGImage) async throws -> [String] {
        let observations = try await DetectBarcodesRequest().perform(on: image)
        try Task.checkCancellation()
        var seen: Set<String> = []
        // Top to bottom, so several codes are copied in the order they are read on screen.
        return observations.sorted { $0.boundingBox.cgRect.midY > $1.boundingBox.cgRect.midY }
            .compactMap(\.payloadString)
            .filter { seen.insert($0).inserted }
    }
}
