// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's audio device priority: enforcement that stays off the main actor.
import Foundation

/// Runs the engine against the live audio system, and only while a lane is on.
@MainActor
final class AudioPriorityManager {
    typealias Direction = AudioPriorityDevice.Direction

    private let transport: AudioPriorityTransport
    private let store: AudioPriorityStore
    private let now: @MainActor () -> Date
    private let sleep: @MainActor (Duration) async throws -> Void
    private let report: @MainActor () -> Void
    private var engine = AudioPriorityEngine(enabled: [])
    private var lifetime: UUID?
    private var timer: Task<Void, Never>?
    private(set) var pump: Task<Void, Never>?
    private(set) var writing: Task<Void, Never>?

    init(
        transport: AudioPriorityTransport, store: AudioPriorityStore, now: @escaping @MainActor () -> Date,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        report: @escaping @MainActor () -> Void
    ) {
        self.transport = transport
        self.store = store
        self.now = now
        self.sleep = sleep
        self.report = report
    }

    isolated deinit { stop() }

    /// Also re-reads the stored lists, so an edit made in Settings is enforced.
    func update(enabled: Set<Direction>, atLaunch: Bool = false) {
        guard !enabled.isEmpty else { return stop() }
        guard let lifetime else { return start(enabled, atLaunch: atLaunch) }
        engine.setEnabled(enabled, now: now())
        for direction in Direction.allCases {
            engine.setList(store.list(for: direction), for: direction, now: now())
        }
        settle(lifetime)
    }

    func stop() {
        lifetime = nil
        timer?.cancel()
        timer = nil
        pump?.cancel()
        pump = nil
    }

    /// At launch the devices found are only a baseline; a lane the user just turned on is enforced.
    private func start(_ enabled: Set<Direction>, atLaunch: Bool) {
        let identity = UUID()
        lifetime = identity
        let lists = Dictionary(uniqueKeysWithValues: Direction.allCases.map { ($0, store.list(for: $0)) })
        engine = AudioPriorityEngine(lists: lists, names: store.names, enabled: atLaunch ? enabled : [])
        engine.setEnabled(enabled, now: now())
        pump = Task { [weak self, transport] in
            do {
                for try await _ in transport.changes() {
                    guard !Task.isCancelled else { return }
                    let snapshot = try? await transport.snapshot()
                    guard let self, self.lifetime == identity else { return }
                    guard let snapshot else {
                        self.report()
                        continue
                    }
                    self.engine.ingest(snapshot, now: self.now())
                    self.settle(identity)
                }
            } catch {
                guard let self, self.lifetime == identity else { return }
                self.report()
            }
        }
    }

    /// Stores what the engine decided and wakes it again when its next deadline falls.
    private func settle(_ identity: UUID) {
        for direction in Direction.allCases { store.save(engine.list(for: direction), for: direction) }
        store.save(names: engine.names)
        timer?.cancel()
        timer = nil
        guard let wake = engine.nextWake else { return }
        let delay = Duration.seconds(max(0, wake.timeIntervalSince(now())))
        timer = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard let self, !Task.isCancelled, self.lifetime == identity else { return }
            self.apply(self.engine.tick(now: self.now()), identity)
            self.settle(identity)
        }
    }

    /// No read-back after a write: some devices apply a successful one a moment later.
    private func apply(_ switches: [AudioPriorityEngine.Switch], _ identity: UUID) {
        for change in switches {
            writing = Task { [weak self, transport, previous = writing] in
                await previous?.value
                guard self?.lifetime == identity else { return }
                do {
                    try await transport.setDefault(uid: change.uid, for: change.direction)
                } catch {
                    guard let self, self.lifetime == identity else { return }
                    self.report()
                }
            }
        }
    }
}
