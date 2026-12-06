// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's window maximizer: the walk stops at the application element.

import Foundation

/// The climb from the element under the pointer to its window.
enum GreenMaximizeWalk {
    static let depth = 32

    /// `isApplication` comes first: a role query turns on a Chromium app's whole accessibility tree.
    static func window<Element>(
        from start: Element, isApplication: (Element) -> Bool, isWindow: (Element) -> Bool,
        window: (Element) -> Element?, parent: (Element) -> Element?
    ) -> Element? {
        var current = start
        for _ in 0..<depth {
            if isApplication(current) { return nil }
            if isWindow(current) { return current }
            guard let next = window(current) ?? parent(current) else { return nil }
            current = next
        }
        return nil
    }
}
