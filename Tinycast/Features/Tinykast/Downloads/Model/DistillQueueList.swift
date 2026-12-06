import Foundation

nonisolated enum DistillQueueList {
    struct Row: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let state: DownloadState
        var note: String
        /// Why a failed or held link stopped, with yt-dlp's per-video prefix cut.
        var reason: String?

        var canRetry: Bool { state.isFinished && state != .done }
        var needsDictationModel: Bool { reason.map(DistillQueueList.needsDictationModel) ?? false }
    }

    struct SharedFailure: Equatable {
        let reason: String
        let count: Int
        let failed: Int

        var needsDictationModel: Bool { DistillQueueList.needsDictationModel(reason) }
    }

    /// Unfinished links in queue order, then failed, cancelled and interrupted, then saved, newest first.
    static func rows(_ jobs: [DownloadJob]) -> [Row] {
        let links = jobs.filter { !$0.source.hasPrefix("/") }
        let savedAt = links.filter { $0.state == .done }
            .reduce(into: [String: Date]()) { $0[$1.source] = max($0[$1.source] ?? .distantPast, finished($1)) }
        let shown = links.enumerated()
            .filter { entry in
                // Folded only when the link saved after this failure; an older save hides nothing.
                guard entry.element.state == .failed, let saved = savedAt[entry.element.source] else { return true }
                return saved <= finished(entry.element)
            }
            .sorted { lhs, rhs in
                let left = rank(lhs.element), right = rank(rhs.element)
                if left != right { return left < right }
                if left == 0 { return lhs.offset < rhs.offset }
                let leftTime = finished(lhs.element), rightTime = finished(rhs.element)
                return leftTime != rightTime ? leftTime > rightTime : lhs.offset < rhs.offset
            }
            .map { Row(id: $0.element.id, name: name($0.element.source), state: $0.element.state,
                       note: note($0.element), reason: reason($0.element)) }
        guard let common = sharedFailure(shown) else { return shown }
        return shown.map { row in
            var row = row
            if row.state == .failed, row.reason == common.reason {
                row.note = String(localized: "Failed", table: "Tinykast")
            }
            return row
        }
    }

    /// The most common reason among failed rows, when at least two share it.
    static func sharedFailure(_ rows: [Row]) -> SharedFailure? {
        let reasons = rows.filter { $0.state == .failed }.compactMap(\.reason)
        let counts = reasons.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        guard let count = counts.values.max(), count >= 2,
              let best = reasons.first(where: { counts[$0] == count }) else { return nil }
        return SharedFailure(reason: best, count: count, failed: rows.count { $0.state == .failed })
    }

    static func failedLine(_ rows: [Row]) -> String {
        String(localized: "\(rows.count { $0.state == .failed }) failed links", table: "Tinykast")
    }

    static func sharedLine(_ shared: SharedFailure) -> String {
        if shared.needsDictationModel {
            return String(localized: "\(shared.count) need a dictation model", table: "Tinykast")
        }
        return String(localized: "\(shared.count) of \(shared.failed): \(shared.reason)", table: "Tinykast")
    }

    static func needsDictationModel(_ reason: String) -> Bool { reason.hasPrefix(modelMissingLead) }

    /// Leads every "no model" reason, so a row can say what its link is waiting for.
    static var modelMissingLead: String { String(localized: "No Dictation model is installed.", table: "Tinykast") }

    private static func finished(_ job: DownloadJob) -> Date { job.finished ?? job.created }

    private static func rank(_ job: DownloadJob) -> Int {
        job.state == .done ? 2 : job.state.isFinished ? 1 : 0
    }

    private static func reason(_ job: DownloadJob) -> String? {
        guard job.state == .failed || job.state == .held, let detail = job.detail, !detail.isEmpty else { return nil }
        return String(detail.trimmingPrefix(#/ERROR: \[[^\]]+\] [^:\s]+: /#))
    }

    static func countLine(_ rows: [Row]) -> String {
        let queued = rows.count { !$0.state.isFinished }
        let failed = rows.count { $0.state == .failed }
        if failed > 0 {
            return String(localized: "\(queued) links queued · \(failed) failed", table: "Tinykast")
        }
        return String(localized: "\(queued) links queued", table: "Tinykast")
    }

    private static func name(_ source: String) -> String {
        let lowercase = source.lowercased()
        guard let scheme = ["https://", "http://"].first(where: { lowercase.hasPrefix($0) }) else { return source }
        let address = source.dropFirst(scheme.count)
        return address.lowercased().hasPrefix("www.") ? String(address.dropFirst("www.".count)) : String(address)
    }

    static func note(_ job: DownloadJob) -> String {
        switch job.state {
        case .held:
            if let detail = job.detail, !detail.isEmpty {
                detail
            } else {
                String(localized: "Held until Run Distill", table: "Tinykast")
            }
        case .waiting: String(localized: "Waiting", table: "Tinykast")
        case .running: job.progress?.stage ?? String(localized: "Running", table: "Tinykast")
        case .done:
            if let output = job.output {
                String(localized: "Saved \(URL(filePath: output).lastPathComponent)", table: "Tinykast")
            } else {
                String(localized: "Saved", table: "Tinykast")
            }
        case .failed:
            if let detail = job.detail, !detail.isEmpty {
                String(localized: "Failed: \(detail)", table: "Tinykast")
            } else {
                String(localized: "Failed", table: "Tinykast")
            }
        case .cancelled: String(localized: "Cancelled", table: "Tinykast")
        case .interrupted: String(localized: "Interrupted", table: "Tinykast")
        }
    }
}
