// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's middle click: press guards, a tap judged as the pad empties.

import Foundation

struct TouchPoint: Equatable, Sendable {
    var id: Int32
    var x: Float
    var y: Float
    var down: Bool
}

/// One trackpad's touch, from the first finger down until the pad is empty again.
struct ThreeFingerGesture {
    static let maxDuration: TimeInterval = 0.35
    /// How far the fingers' centre may travel, in pad widths, before the touch is a swipe.
    static let maxTravel: Float = 0.03
    /// A pinch keeps its centre still, so the fingers' spread is watched as well.
    static let maxSpreadChange: Float = 0.04

    private struct Shape {
        let x: Float
        let y: Float
        let spread: Float

        init(_ fingers: [TouchPoint]) {
            let count = Float(fingers.count)
            let centreX = fingers.reduce(0) { $0 + $1.x } / count
            let centreY = fingers.reduce(0) { $0 + $1.y } / count
            x = centreX
            y = centreY
            spread = fingers.reduce(0) { $0 + hypot($1.x - centreX, $1.y - centreY) } / count
        }
    }

    private var began: TimeInterval?
    private var origin: Shape?
    private var spent = false

    private(set) var threeDown = false

    /// True when the touch that just ended was a three-finger tap.
    mutating func frame(_ touches: [TouchPoint], at time: TimeInterval) -> Bool {
        let down = touches.filter(\.down)
        threeDown = down.count == 3
        guard !down.isEmpty else {
            defer {
                began = nil
                origin = nil
                spent = false
            }
            // A finger lifting while others rest is a brush or a scroll; only an empty pad ends a tap.
            guard let began, origin != nil, !spent else { return false }
            return (0...Self.maxDuration).contains(time - began)
        }
        if began == nil { began = time }
        if down.count > 3 { spent = true }
        guard down.count == 3, !spent else { return false }
        let shape = Shape(down)
        guard let origin else {
            self.origin = shape
            return false
        }
        if max(abs(shape.x - origin.x), abs(shape.y - origin.y)) > Self.maxTravel
            || abs(shape.spread - origin.spread) > Self.maxSpreadChange
        {
            spent = true
        }
        return false
    }

    /// A button pressed during the touch makes it a click, never also a tap.
    mutating func claimClick() {
        if began != nil { spent = true }
    }
}

enum MiddleClickGuards {
    static let fingerFreshness: TimeInterval = 0.25
    static let minimumSettle: TimeInterval = 0.04
    static let repeatGuard: TimeInterval = 0.30
    static let keyboardIdle: TimeInterval = 0.5

    enum ThreeFingerPress: Equatable, Sendable {
        case middle
        case bounce
        case plain
    }

    static func press(
        threeDown: Bool, frameAge: TimeInterval, settledFor: TimeInterval, sinceLastMiddle: TimeInterval?
    ) -> ThreeFingerPress {
        guard threeDown, (0...fingerFreshness).contains(frameAge) else { return .plain }
        // The trackpad's repeat click passes the settle guard, so the bounce is judged first.
        if let sinceLastMiddle, (0..<repeatGuard).contains(sinceLastMiddle) { return .bounce }
        return settledFor >= minimumSettle ? .middle : .plain
    }

    static func tapAllowed(secondsSinceKeyDown: TimeInterval) -> Bool { secondsSinceKeyDown >= keyboardIdle }
}

/// Every trackpad's gesture plus the last middle click; the engine's lock owns it.
struct ThreeFingerPads {
    private struct PadTrack {
        var gesture = ThreeFingerGesture()
        var lastFrame: TimeInterval = 0
        var threeSince: TimeInterval?
        var touching = false
    }

    private var pads: [Int: PadTrack] = [:]
    private var lastMiddle: TimeInterval?

    /// `time` is the device's frame clock, `now` the uptime clock the presses are judged on.
    mutating func frame(device: Int, touches: [TouchPoint], at time: TimeInterval, now: TimeInterval) -> Bool {
        var pad = pads[device] ?? PadTrack()
        let tapped = pad.gesture.frame(touches, at: time)
        pad.lastFrame = now
        pad.touching = touches.contains(where: \.down)
        if !pad.gesture.threeDown {
            pad.threeSince = nil
        } else if pad.threeSince == nil {
            pad.threeSince = now
        }
        pads[device] = pad
        return tapped
    }

    mutating func press(at now: TimeInterval) -> MiddleClickGuards.ThreeFingerPress {
        let threePad = pads.filter { $0.value.gesture.threeDown }.max { $0.value.lastFrame < $1.value.lastFrame }
        // The click carries no device: with fingers on another pad it may have come from there.
        let otherPadTouched = pads.contains { device, pad in
            device != threePad?.key && pad.touching && now - pad.lastFrame <= MiddleClickGuards.fingerFreshness
        }
        let result = MiddleClickGuards.press(
            threeDown: threePad != nil && !otherPadTouched, frameAge: now - (threePad?.value.lastFrame ?? -.infinity),
            settledFor: threePad?.value.threeSince.map { now - $0 } ?? 0, sinceLastMiddle: lastMiddle.map { now - $0 })
        for device in pads.keys { pads[device]?.gesture.claimClick() }
        return result
    }

    mutating func markMiddleClick(at now: TimeInterval) { lastMiddle = now }
}
