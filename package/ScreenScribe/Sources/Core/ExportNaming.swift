import Foundation

/// Collision-safe names for batch folders and export files. Pure functions so
/// the naming policy can be verified without touching the filesystem.
public enum ExportNaming {
    public static func sanitizedFilename(
        _ name: String,
        fallback: String = "screen-recording"
    ) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        var cleaned = name
            .components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix(".") || cleaned.hasSuffix(" ") {
            cleaned.removeLast()
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    /// Conservative stem for screenshot files and folders referenced from
    /// Word and LaTeX. Keeps only letters, numbers, hyphens, and underscores.
    public static func filesystemStem(_ name: String, fallback: String = "screenshot") -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        var result = ""
        var lastWasSeparator = false
        for scalar in name.unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !lastWasSeparator {
                result.append("-")
                lastWasSeparator = true
            }
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if result.isEmpty { return fallback }
        return String(result.prefix(90))
    }

    /// Appends `-2`, `-3`, … before the format suffix rather than overwriting an
    /// existing file. `existing` is compared case-insensitively so a case-only
    /// difference cannot silently replace a file on a default macOS volume.
    public static func uniqueFilename(
        baseName: String,
        filenameSuffix: String,
        fileExtension: String,
        existing: Set<String>
    ) -> String {
        let base = sanitizedFilename(baseName)
        let taken = Set(existing.map { $0.lowercased() })
        var attempt = 1
        while true {
            let stem = attempt == 1 ? base : "\(base)-\(attempt)"
            let candidate = "\(stem)\(filenameSuffix).\(fileExtension)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            attempt += 1
        }
    }

    /// Per-recording folder name. Two source files sharing a basename receive
    /// distinct folders (`name`, `name-2`) instead of merging their outputs.
    public static func uniqueDirectoryName(
        baseName: String,
        existing: Set<String>
    ) -> String {
        let base = sanitizedFilename(baseName, fallback: "recording")
        let taken = Set(existing.map { $0.lowercased() })
        var attempt = 1
        while true {
            let candidate = attempt == 1 ? base : "\(base)-\(attempt)"
            if !taken.contains(candidate.lowercased()) { return candidate }
            attempt += 1
        }
    }

    public static func batchFolderName(
        date: Date = .now,
        calendar: Calendar = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        return "ScreenRecordingScribe Batch \(formatter.string(from: date))"
    }

    /// Existing names must be filtered to files (not folders) by the caller
    /// when a filename collision is being resolved.
    public static func existingNames(in directory: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names)
    }
}
