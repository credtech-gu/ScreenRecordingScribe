import Foundation

/// Lifecycle state for one recording inside a serial batch.
public enum BatchItemStatus: String, Codable, CaseIterable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled

    public var title: String {
        switch self {
        case .queued: "Queued"
        case .running: "Running"
        case .completed: "Completed"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    /// A finished item has reached a stable terminal state and can be removed
    /// or cleared without interrupting work in progress.
    public var isFinished: Bool {
        switch self {
        case .completed, .failed, .cancelled: true
        case .queued, .running: false
        }
    }

    public var isRemovable: Bool { self != .running }
}

/// Lightweight queue metadata for one recording. The full `TranscriptDocument`
/// is persisted as lossless JSON in `documentURL` and never retained by the
/// queue, because OCR evidence makes documents large on long recordings.
public struct BatchAnalysisItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var sourceURL: URL
    public var status: BatchItemStatus
    public var phase: AnalysisPhase
    public var progress: Double
    public var detail: String
    public var duration: Double?
    public var contextSummary: String?
    public var documentURL: URL?
    public var workingDirectory: URL?
    public var exportDirectory: URL?
    public var exportedURLs: [URL]
    public var errorMessage: String?
    public var addedAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    /// Formats requested when this item was analysed. Re-export uses these.
    public var requestedFormats: [TranscriptFormat] = []
    /// Formats that could not be written or whose media reference failed.
    public var failedFormats: [TranscriptFormat] = []
    /// Non-fatal export problems; analysis itself may still be complete.
    public var exportWarnings: [String] = []
    /// True after an analyst saves edits back to the batch document.
    public var isEdited: Bool = false

    public init(
        id: UUID = UUID(),
        sourceURL: URL,
        status: BatchItemStatus = .queued,
        phase: AnalysisPhase = .idle,
        progress: Double = 0,
        detail: String = "Queued for local analysis.",
        duration: Double? = nil,
        contextSummary: String? = nil,
        documentURL: URL? = nil,
        workingDirectory: URL? = nil,
        exportDirectory: URL? = nil,
        exportedURLs: [URL] = [],
        errorMessage: String? = nil,
        addedAt: Date = .now,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        requestedFormats: [TranscriptFormat] = [],
        failedFormats: [TranscriptFormat] = [],
        exportWarnings: [String] = [],
        isEdited: Bool = false
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.status = status
        self.phase = phase
        self.progress = progress
        self.detail = detail
        self.duration = duration
        self.contextSummary = contextSummary
        self.documentURL = documentURL
        self.workingDirectory = workingDirectory
        self.exportDirectory = exportDirectory
        self.exportedURLs = exportedURLs
        self.errorMessage = errorMessage
        self.addedAt = addedAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.requestedFormats = requestedFormats
        self.failedFormats = failedFormats
        self.exportWarnings = exportWarnings
        self.isEdited = isEdited
    }

    public var displayName: String { sourceURL.lastPathComponent }

    public var baseName: String {
        sourceURL.deletingPathExtension().lastPathComponent
    }

    public var hasExportIssues: Bool {
        !failedFormats.isEmpty || !exportWarnings.isEmpty
    }

    public var progressText: String {
        switch status {
        case .running:
            "\(Int((min(max(progress, 0), 1) * 100).rounded()))%"
        case .completed:
            "100%"
        case .queued:
            "Waiting"
        case .failed, .cancelled:
            status.title
        }
    }
}

public struct BatchSummary: Equatable, Sendable {
    public var total: Int
    public var queued: Int
    public var running: Int
    public var completed: Int
    public var failed: Int
    public var cancelled: Int
    public var runningProgress: Double

    public var finished: Int { completed + failed + cancelled }

    /// Settled items count fully; the active item contributes its own progress.
    /// This keeps the overall bar honest without making cancelled work look
    /// incomplete forever.
    public var overallProgress: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, (Double(finished) + runningProgress) / Double(total)))
    }

    public init(
        total: Int = 0,
        queued: Int = 0,
        running: Int = 0,
        completed: Int = 0,
        failed: Int = 0,
        cancelled: Int = 0,
        runningProgress: Double = 0
    ) {
        self.total = total
        self.queued = queued
        self.running = running
        self.completed = completed
        self.failed = failed
        self.cancelled = cancelled
        self.runningProgress = runningProgress
    }
}

/// Deterministic, value-typed queue. Every transition is explicit so the app
/// coordinator and the command-line verifier exercise the same rules.
public struct BatchQueue: Codable, Equatable, Sendable {
    public private(set) var items: [BatchAnalysisItem]

    public init(items: [BatchAnalysisItem] = []) {
        self.items = items
    }

    public var summary: BatchSummary {
        var result = BatchSummary(total: items.count)
        for item in items {
            switch item.status {
            case .queued: result.queued += 1
            case .running:
                result.running += 1
                result.runningProgress += min(max(item.progress, 0), 1)
            case .completed: result.completed += 1
            case .failed: result.failed += 1
            case .cancelled: result.cancelled += 1
            }
        }
        return result
    }

    public var hasRunningItem: Bool { items.contains { $0.status == .running } }

    /// Adds new recordings in order. Exact duplicate source paths are ignored
    /// so repeated drops cannot analyse the same file twice by accident; two
    /// different files with the same basename are still accepted.
    @discardableResult
    public mutating func add(urls: [URL]) -> [UUID] {
        var added: [UUID] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            if items.contains(where: { $0.sourceURL.standardizedFileURL == standardized }) {
                continue
            }
            let item = BatchAnalysisItem(sourceURL: standardized)
            items.append(item)
            added.append(item.id)
        }
        return added
    }

    public func nextQueued() -> BatchAnalysisItem? {
        items.first { $0.status == .queued }
    }

    @discardableResult
    public mutating func markRunning(_ id: UUID, at date: Date = .now) -> Bool {
        guard !hasRunningItem,
              let index = items.firstIndex(where: { $0.id == id }),
              items[index].status == .queued
        else { return false }
        items[index].status = .running
        items[index].phase = .inspecting
        items[index].progress = 0
        items[index].detail = "Preparing local analysis."
        items[index].startedAt = date
        items[index].finishedAt = nil
        items[index].errorMessage = nil
        return true
    }

    public mutating func updateProgress(
        _ id: UUID,
        progress: Double,
        phase: AnalysisPhase,
        detail: String
    ) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].status == .running
        else { return }
        items[index].progress = min(max(progress, 0), 1)
        items[index].phase = phase
        items[index].detail = detail
    }

    public mutating func complete(
        _ id: UUID,
        documentURL: URL?,
        duration: Double?,
        contextSummary: String?,
        exportDirectory: URL?,
        exportedURLs: [URL],
        requestedFormats: [TranscriptFormat] = [],
        failedFormats: [TranscriptFormat] = [],
        exportWarnings: [String] = [],
        at date: Date = .now
    ) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .completed
        items[index].phase = .complete
        items[index].progress = 1
        items[index].detail = exportWarnings.isEmpty
            ? "Transcript ready for review and export."
            : "Transcript complete with export warnings."
        items[index].documentURL = documentURL
        items[index].duration = duration
        items[index].contextSummary = contextSummary
        items[index].exportDirectory = exportDirectory
        items[index].exportedURLs = exportedURLs
        items[index].requestedFormats = requestedFormats
        items[index].failedFormats = failedFormats
        items[index].exportWarnings = exportWarnings
        items[index].errorMessage = nil
        items[index].finishedAt = date
    }

    public mutating func fail(_ id: UUID, message: String, at date: Date = .now) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = .failed
        items[index].phase = .failed
        items[index].detail = "Analysis stopped."
        items[index].errorMessage = message
        items[index].finishedAt = date
    }

    public mutating func cancel(_ id: UUID, at date: Date = .now) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].status == .running || items[index].status == .queued
        else { return }
        items[index].status = .cancelled
        items[index].phase = .cancelled
        items[index].detail = "The analysis was cancelled."
        items[index].finishedAt = date
    }

    /// Cancels every item still waiting. Completed items are untouched. Returns
    /// the identifiers that changed, which the UI can use for selection fixes.
    @discardableResult
    public mutating func cancelAllQueued(at date: Date = .now) -> [UUID] {
        var cancelled: [UUID] = []
        for index in items.indices where items[index].status == .queued {
            items[index].status = .cancelled
            items[index].phase = .cancelled
            items[index].detail = "The batch was cancelled before this item started."
            items[index].finishedAt = date
            cancelled.append(items[index].id)
        }
        return cancelled
    }

    /// Retries a failed or cancelled item by putting it back at the end of the
    /// queue. Running work is never disturbed.
    @discardableResult
    public mutating func retry(_ id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].status == .failed || items[index].status == .cancelled
        else { return false }
        items[index].status = .queued
        items[index].phase = .idle
        items[index].progress = 0
        items[index].detail = "Queued for local analysis."
        items[index].errorMessage = nil
        items[index].startedAt = nil
        items[index].finishedAt = nil
        return true
    }

    /// Puts an item back at the end of the queue without counting it as a
    /// failure. Used when a shared prerequisite such as the local speech model
    /// stops the batch; the item can resume after the problem is fixed.
    @discardableResult
    public mutating func requeue(_ id: UUID, detail: String = "Queued for local analysis.") -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].status == .running || items[index].status == .failed
        else { return false }
        items[index].status = .queued
        items[index].phase = .idle
        items[index].progress = 0
        items[index].detail = detail
        items[index].errorMessage = nil
        items[index].startedAt = nil
        items[index].finishedAt = nil
        return true
    }

    /// Marks an item as edited after an explicit save from Review.
    public mutating func markEdited(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isEdited = true
    }

    /// Records a re-export result without re-running analysis.
    public mutating func updateExportOutcome(
        _ id: UUID,
        exportedURLs: [URL],
        requestedFormats: [TranscriptFormat],
        failedFormats: [TranscriptFormat],
        warnings: [String]
    ) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].exportedURLs = exportedURLs
        items[index].requestedFormats = requestedFormats
        items[index].failedFormats = failedFormats
        items[index].exportWarnings = warnings
        if items[index].status == .completed {
            items[index].detail = warnings.isEmpty
                ? "Transcript ready for review and export."
                : "Transcript complete with export warnings."
        }
    }

    /// After a relaunch, an item that was running has no live task. Put it back
    /// at the front of the queue so the analyst can resume it deliberately.
    @discardableResult
    public mutating func recoverInterruptedItems() -> [UUID] {
        var recovered: [UUID] = []
        for index in items.indices where items[index].status == .running {
            items[index].status = .queued
            items[index].phase = .idle
            items[index].progress = 0
            items[index].detail = "Interrupted by app exit; ready to resume."
            items[index].errorMessage = nil
            items[index].startedAt = nil
            recovered.append(items[index].id)
        }
        return recovered
    }

    /// Fills in a media duration before analysis so the batch can estimate
    /// remaining time. Does not overwrite a duration already known.
    public mutating func setDuration(_ id: UUID, duration: Double) {
        guard duration.isFinite, duration > 0,
              let index = items.firstIndex(where: { $0.id == id }),
              items[index].duration == nil
        else { return }
        items[index].duration = duration
    }

    @discardableResult
    public mutating func remove(_ id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }),
              items[index].status != .running
        else { return false }
        items.remove(at: index)
        return true
    }

    /// Removes completed, failed, and cancelled items. Running and queued work
    /// stays in place.
    @discardableResult
    public mutating func clearFinished() -> [UUID] {
        let removed = items.filter(\.status.isFinished).map(\.id)
        items.removeAll { $0.status.isFinished }
        return removed
    }

    /// Removes everything. Returns false while an item is running so the queue
    /// cannot lose the active item out from under the coordinator.
    @discardableResult
    public mutating func clearAll() -> Bool {
        guard !hasRunningItem else { return false }
        items.removeAll()
        return true
    }
}

public enum BatchFormats {
    /// Deterministic export order. An empty selection falls back to plain text.
    public static func normalized(_ formats: Set<TranscriptFormat>) -> [TranscriptFormat] {
        let requested = formats.isEmpty ? Set([TranscriptFormat.plainText]) : formats
        return TranscriptFormat.allCases.filter { requested.contains($0) }
    }
}

extension TranscriptDocument {
    /// Compact application/service summary for the batch table. Labels already
    /// come from `ApplicationContextAnalyzer`, so OCR junk never reaches here.
    public var applicationContextSummary: String {
        var seen = Set<String>()
        var labels: [String] = []
        for event in screenEvents.sorted(by: { $0.start < $1.start }) {
            guard let label = event.application?.focusLabel else { continue }
            if seen.insert(label).inserted { labels.append(label) }
        }
        guard let first = labels.first else { return "Screen only" }
        if labels.count == 1 { return first }
        if labels.count == 2 { return labels.joined(separator: " · ") }
        return "\(first) +\(labels.count - 1)"
    }
}
