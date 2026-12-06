import Foundation

enum NoiseControlSwitcher {
    struct Outcome: Equatable, Sendable {
        let headset: String
        let mode: NoiseControlMode
    }

    /// Switches, then reads the mode back: a headset that refuses is a failure, never a false success.
    @concurrent
    static func run(_ request: NoiseControlRequest, backend: NoiseControlBackend) async throws -> Outcome {
        guard !backend.bluetoothDenied() else { throw NoiseControlError.bluetoothPermissionDenied }
        guard let headset = await backend.headset() else { throw NoiseControlError.noCapableHeadset }
        let target = try NoiseControlPolicy.target(for: request, state: headset).get()
        let outcome = Outcome(headset: headset.name, mode: target)
        guard headset.currentMode != target else { return outcome }
        var actual = headset.currentMode
        for route in NoiseControlBackend.Route.allCases {
            try Task.checkCancellation()
            do { try await backend.apply(headset.address, target, route) } catch is NoiseControlError { continue }
            for _ in 0..<NoiseControlPolicy.confirmAttempts {
                actual = await backend.currentMode(headset.address)
                if actual == target { return outcome }
                try await backend.sleep(NoiseControlPolicy.confirmInterval)
            }
        }
        throw NoiseControlError.verificationTimedOut(expected: target, actual: actual)
    }
}

enum AACPFallback {
    /// The channel is closed on every path once it opened, so a failed write never leaves it up.
    static func send(
        _ mode: NoiseControlMode, over link: any AACPLink, sleep: (Duration) async throws -> Void
    ) async throws {
        try link.open(psm: AACPPacket.psm)
        defer { link.close() }
        try link.write(AACPPacket.handshake)
        try await sleep(AACPPacket.handshakePause)
        try link.write(AACPPacket.setListeningMode(mode))
    }
}
