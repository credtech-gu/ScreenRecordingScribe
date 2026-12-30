import Foundation

/// On-disk storage for the local transcription models. Models live in
/// Application Support so a 256 GB Mac is not filled by a hidden cache, and
/// stale Whisper checkpoints can be removed when the model plan changes.
public struct TranscriptionModelStore: Sendable {
    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("ScreenScribe/Models", isDirectory: true)
    }

    public init() {}

    public static func freeSpace(at directory: URL) -> Int64? {
        var target = directory
        if !FileManager.default.fileExists(atPath: target.path) {
            target = directory.deletingLastPathComponent()
        }
        let values = try? target.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        return values?.volumeAvailableCapacityForImportantUsage
            ?? values?.volumeAvailableCapacity.map(Int64.init)
    }

    public static func cachedModelBytes(in root: URL) -> Int64 {
        modelDirectories(in: root, keeping: []).reduce(0) { $0 + directoryBytes($1) }
    }

    /// Deletes Whisper model folders that are no longer part of the active
    /// plan. Only real Core ML model folders are touched; other caches under
    /// the same root are left alone.
    @discardableResult
    public static func removeStaleModels(in root: URL, keeping folderNames: Set<String>) -> Int64 {
        var freed: Int64 = 0
        for directory in modelDirectories(in: root, keeping: folderNames) {
            freed += directoryBytes(directory)
            try? FileManager.default.removeItem(at: directory)
        }
        return freed
    }

    private static func modelDirectories(in root: URL, keeping folderNames: Set<String>) -> [URL] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var found: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let name = url.lastPathComponent
            guard name.hasPrefix("openai_whisper-") || name.hasPrefix("distil-whisper_") else {
                continue
            }
            let contents = (try? fileManager.contentsOfDirectory(atPath: url.path)) ?? []
            guard contents.contains(where: {
                $0.hasPrefix("MelSpectrogram") || $0.hasPrefix("AudioEncoder")
            }) else {
                continue
            }
            if !folderNames.contains(name) {
                found.append(url)
            }
            enumerator.skipDescendants()
        }
        return found
    }

    private static func directoryBytes(_ directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            total += Int64(size)
        }
        return total
    }
}
