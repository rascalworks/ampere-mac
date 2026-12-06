import Foundation

/// Scans a local directory for supported audio files.
public struct LibraryScanner: Sendable {
    public struct ScanResult: Sendable {
        public let folder: URL
        public let urls: [URL]
        public let truncated: Bool
        public let scannedAt: Date
    }

    public static let maxFiles = 5_000
    public static let maxDepth = 12

    /// Synchronously enumerates audio file URLs under `folderURL` (up to `maxFiles` and `maxDepth`).
    public static func scanURLs(in folderURL: URL) throws -> ScanResult {
        SecurityScopedAccess.retain(folderURL)
        let rootPath = folderURL.standardizedFileURL.path
        let rootComponentsCount = folderURL.standardizedFileURL.pathComponents.count

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            throw CocoaError(.fileReadNoSuchFile)
        }

        var collected: [URL] = []
        var truncated = false

        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw CocoaError(.fileReadUnknown)
        }

        for case let fileURL as URL in enumerator {
            let depth = fileURL.standardizedFileURL.pathComponents.count - rootComponentsCount
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }

            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }

            if Track.isSupported(url: fileURL) {
                if collected.count >= maxFiles {
                    truncated = true
                    break
                }
                collected.append(fileURL)
            }
        }

        collected.sort {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        return ScanResult(
            folder: folderURL,
            urls: collected,
            truncated: truncated,
            scannedAt: Date()
        )
    }
}
