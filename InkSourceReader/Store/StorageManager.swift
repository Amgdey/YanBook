import Foundation
import BookSourceEngine

/// Atomic JSON & chapter-cache persistence layer in Application Support.
final class StorageManager {
    static let shared = StorageManager()

    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.yanbook.storage.io", qos: .utility)
    private let baseDirectory: URL
    private let cacheDirectory: URL
    private let coversDirectory: URL
    private let localBooksDirectory: URL

    private init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        self.baseDirectory = appSupport.appendingPathComponent("InkSourceReader", isDirectory: true)
        self.cacheDirectory = baseDirectory.appendingPathComponent("ChapterCache", isDirectory: true)
        self.coversDirectory = baseDirectory.appendingPathComponent("Covers", isDirectory: true)
        self.localBooksDirectory = baseDirectory.appendingPathComponent("LocalBooks", isDirectory: true)
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: localBooksDirectory, withIntermediateDirectories: true)
    }

    private var booksURL: URL { baseDirectory.appendingPathComponent("bookshelf.json") }
    private var sourcesURL: URL { baseDirectory.appendingPathComponent("book_sources.json") }
    private var settingsURL: URL { baseDirectory.appendingPathComponent("reader_settings.json") }
    private var searchHistoryURL: URL { baseDirectory.appendingPathComponent("search_history.json") }
    private var readingStatsURL: URL { baseDirectory.appendingPathComponent("reading_stats.json") }
    private var syncConfigURL: URL { baseDirectory.appendingPathComponent("sync_config.json") }

    // MARK: - Bookshelf

    func loadBooks() -> [BookshelfBook]? {
        load([BookshelfBook].self, from: booksURL)
    }

    func saveBooks(_ books: [BookshelfBook]) {
        save(books, to: booksURL)
    }

    // MARK: - Book Sources

    func loadSources() -> [BookSource]? {
        load([BookSource].self, from: sourcesURL)
    }

    func saveSources(_ sources: [BookSource]) {
        save(sources, to: sourcesURL)
    }

    // MARK: - Reader Settings

    func loadSettings() -> ReaderSettings {
        load(ReaderSettings.self, from: settingsURL) ?? ReaderSettings()
    }

    func saveSettings(_ settings: ReaderSettings) {
        save(settings, to: settingsURL)
    }

    // MARK: - Search History

    func loadSearchHistory() -> [String] {
        load([String].self, from: searchHistoryURL) ?? []
    }

    func saveSearchHistory(_ history: [String]) {
        save(history, to: searchHistoryURL)
    }

    // MARK: - Reading Stats

    func loadReadingStats() -> ReadingStats {
        load(ReadingStats.self, from: readingStatsURL) ?? ReadingStats()
    }

    func saveReadingStats(_ stats: ReadingStats) {
        save(stats, to: readingStatsURL)
    }

    // MARK: - Cross-Device Sync Config

    func loadSyncConfig() -> SyncConfig {
        load(SyncConfig.self, from: syncConfigURL) ?? SyncConfig()
    }

    func saveSyncConfig(_ config: SyncConfig) {
        save(config, to: syncConfigURL)
    }

    // MARK: - Chapter Content Cache

    private static let unsafeIdChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").inverted

    private func sanitizedBookId(_ bookId: String) -> String {
        bookId.components(separatedBy: Self.unsafeIdChars).joined(separator: "_")
    }

    private func chapterFileURL(bookId: String, chapterIndex: Int, createDir: Bool = false) -> URL {
        let safeId = sanitizedBookId(bookId)
        let dir = cacheDirectory.appendingPathComponent(safeId, isDirectory: true)
        if createDir {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("\(chapterIndex).txt")
    }

    func loadCachedChapter(bookId: String, chapterIndex: Int) -> String? {
        let url = chapterFileURL(bookId: bookId, chapterIndex: chapterIndex, createDir: false)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func saveCachedChapter(_ content: String, bookId: String, chapterIndex: Int) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let url = self.chapterFileURL(bookId: bookId, chapterIndex: chapterIndex, createDir: true)
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func isChapterCached(bookId: String, chapterIndex: Int) -> Bool {
        fileManager.fileExists(atPath: chapterFileURL(bookId: bookId, chapterIndex: chapterIndex, createDir: false).path)
    }

    func cachedChapterStats(for bookId: String) -> (count: Int, bytes: Int64) {
        let safeId = sanitizedBookId(bookId)
        let dir = cacheDirectory.appendingPathComponent(safeId, isDirectory: true)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0)
        }
        var count = 0
        var totalBytes: Int64 = 0
        for u in urls where u.pathExtension == "txt" {
            count += 1
            if let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                totalBytes += Int64(sz)
            }
        }
        return (count, totalBytes)
    }

    func removeChapterCacheOnly(for bookId: String) {
        let safeId = sanitizedBookId(bookId)
        let dir = cacheDirectory.appendingPathComponent(safeId, isDirectory: true)
        try? fileManager.removeItem(at: dir)
    }

    func removeCache(for bookId: String) {
        let safeId = sanitizedBookId(bookId)
        ioQueue.async { [weak self] in
            guard let self else { return }
            let dir = self.cacheDirectory.appendingPathComponent(safeId, isDirectory: true)
            try? self.fileManager.removeItem(at: dir)
            let coverFile = self.coversDirectory.appendingPathComponent("\(safeId).jpg")
            try? self.fileManager.removeItem(at: coverFile)
            let localDir = self.localBooksDirectory.appendingPathComponent(safeId, isDirectory: true)
            try? self.fileManager.removeItem(at: localDir)
        }
    }

    // MARK: - Preserved Local Book Originals (for WebDAV upload & KOSync hash)

    @discardableResult
    func saveLocalBookOriginal(_ data: Data, fileName: String, for bookId: String) -> URL? {
        let safeId = sanitizedBookId(bookId)
        let dir = localBooksDirectory.appendingPathComponent(safeId, isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeFileName = (fileName as NSString).lastPathComponent
        let dest = dir.appendingPathComponent(safeFileName.isEmpty ? "book.txt" : safeFileName)
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }

    func localBookOriginalURL(for bookId: String, fileName: String?) -> URL? {
        let safeId = sanitizedBookId(bookId)
        let dir = localBooksDirectory.appendingPathComponent(safeId, isDirectory: true)
        if let fileName, !fileName.isEmpty {
            let exact = dir.appendingPathComponent((fileName as NSString).lastPathComponent)
            if fileManager.fileExists(atPath: exact.path) { return exact }
        }
        guard let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first
    }

    // MARK: - Local Scraped Covers (Sandbox-UUID-Safe)

    static let localCoverScheme = "localcover://"

    func saveCoverImage(_ data: Data, for bookId: String) -> URL? {
        let safeId = sanitizedBookId(bookId)
        let url = coversDirectory.appendingPathComponent("\(safeId).jpg")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Returns a sandbox-independent cover reference (`localcover://<safeId>.jpg`) that survives
    /// iOS app re-signing / reinstall container UUID changes.
    func localCoverReference(for bookId: String, version: Int? = nil) -> String {
        let safeId = sanitizedBookId(bookId)
        if let version {
            return "\(Self.localCoverScheme)\(safeId).jpg?v=\(version)"
        }
        return "\(Self.localCoverScheme)\(safeId).jpg"
    }

    func localCoverURL(for bookId: String) -> URL? {
        let safeId = sanitizedBookId(bookId)
        let url = coversDirectory.appendingPathComponent("\(safeId).jpg")
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// Resolves either `localcover://<file>` or a legacy/rotated `file:///.../Covers/<file>` URL
    /// to the live file URL inside the current app sandbox's `Covers/` directory.
    func resolveLocalCoverFileURL(from urlString: String) -> URL? {
        let withoutQuery = urlString.components(separatedBy: "?").first ?? urlString
        if withoutQuery.hasPrefix(Self.localCoverScheme) {
            let fileName = String(withoutQuery.dropFirst(Self.localCoverScheme.count))
                .removingPercentEncoding ?? String(withoutQuery.dropFirst(Self.localCoverScheme.count))
            let safeName = (fileName as NSString).lastPathComponent
            guard !safeName.isEmpty else { return nil }
            let candidate = coversDirectory.appendingPathComponent(safeName)
            return fileManager.fileExists(atPath: candidate.path) ? candidate : nil
        }

        if let url = URL(string: withoutQuery), url.isFileURL {
            if fileManager.fileExists(atPath: url.path) {
                return url
            }
            // Recover covers whose saved `file://` URL still points to a previous iOS container UUID
            let fileName = url.lastPathComponent
            if !fileName.isEmpty {
                let relocated = coversDirectory.appendingPathComponent(fileName)
                if fileManager.fileExists(atPath: relocated.path) {
                    return relocated
                }
            }
        }
        return nil
    }

    func clearAllCache() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? self.fileManager.removeItem(at: self.cacheDirectory)
            try? self.fileManager.createDirectory(at: self.cacheDirectory, withIntermediateDirectories: true)
        }
    }

    // MARK: - Generic JSON IO

    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, to url: URL) {
        ioQueue.async {
            let encoder = JSONEncoder()
            guard let data = try? encoder.encode(value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
