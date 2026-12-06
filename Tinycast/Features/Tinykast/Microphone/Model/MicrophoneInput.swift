// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's mic mute support: capture is silent only at volume zero.

import Foundation

struct MicrophoneInput: Equatable, Sendable {
    struct Level: Codable, Equatable, Sendable {
        let element: UInt32
        let value: Float
    }

    enum Control: Sendable {
        case mute
        case volume
    }

    enum Failure: Error, Equatable, Sendable {
        case noInputs
        case read(Int32)
        case write(String, Int32)
        case unavailable(String)
        case unsupported(String)
        case changedControls(String)
        case invalidSavedLevels
    }

    let id: UInt32
    let uid: String
    var mute: [Level]
    var volume: [Level]

    /// The volume is what recording apps hear: an engaged switch over a live level is not silence.
    var isSilenced: Bool {
        volume.isEmpty ? !mute.isEmpty && mute.allSatisfy { $0.value != 0 } : volume.allSatisfy { $0.value == 0 }
    }

    static func valid(_ levels: [Level]) -> Bool {
        !levels.isEmpty && Set(levels.map(\.element)).count == levels.count
            && levels.allSatisfy { $0.value.isFinite && (0...1).contains($0.value) }
    }

    /// A saved zero would make unmute restore silence.
    static func savable(_ volume: [Level]) -> Bool {
        valid(volume) && volume.contains { $0.value > 0 }
    }
}
