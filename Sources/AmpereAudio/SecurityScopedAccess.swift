import Foundation

/// Holds onto security-scoped URLs from the open panel, the folder picker, and drag-and-drop.
///
/// Those URLs go dead when the picker callback returns unless access is started first.
/// Playback reads the file later, so the grant has to last for the session.
public enum SecurityScopedAccess: Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var retained: [URL] = []

    @discardableResult
    public static func retain(_ url: URL) -> Bool {
        guard url.startAccessingSecurityScopedResource() else { return false }
        remember(url)
        return true
    }

    public static func retain(_ urls: [URL]) {
        for url in urls {
            retain(url)
        }
    }

    /// Returns a URL that stays readable after the open panel returns.
    ///
    /// The panel's own grant ends when the function that presented it returns.
    /// A security-scoped bookmark keeps the file open for playback, which is
    /// what MP3s in Downloads and Music need.
    public static func persist(_ url: URL) -> URL {
        if let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            var stale = false
            if let resolved = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), resolved.startAccessingSecurityScopedResource() {
                remember(resolved)
                return resolved
            }
        }
        if url.startAccessingSecurityScopedResource() {
            remember(url)
        }
        return url
    }

    public static func persist(_ urls: [URL]) -> [URL] {
        urls.map(persist)
    }

    private static func remember(_ url: URL) {
        lock.lock()
        retained.append(url)
        lock.unlock()
    }
}
