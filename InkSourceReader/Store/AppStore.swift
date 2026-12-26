import Foundation
import Observation
import SwiftUI
import BookSourceEngine

@MainActor
@Observable
final class AppStore {
    var books: [BookshelfBook] = []
    var sources: [BookSource] = []
    private(set) var sourcesRevision: Int = 0
    private(set) var enabledSourceCount: Int = 0
    private(set) var searchableAllCount: Int = 0
    private(set) var searchableNovelCount: Int = 0
    private(set) var searchableComicCount: Int = 0
    private(set) var sourceGroups: [String] = []
    var settings: ReaderSettings
    var searchHistory: [String] = []
    var customFonts: [CustomFontRecord] = []
    var readingStats: ReadingStats
    var syncConfig: SyncConfig

    @ObservationIgnored private let storage = StorageManager.shared
    @ObservationIgnored private let service = BookSourceService.shared
    @ObservationIgnored private let fontManager = CustomFontManager.shared
    @ObservationIgnored private var pendingBooksSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSettingsSaveTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSourcesSaveTask: Task<Void, Never>?
    @ObservationIgnored private var sourceIndexByUrl: [String: Int] = [:]
    @ObservationIgnored private var respondTimesByUrl: [String: Int64] = [:]
    @ObservationIgnored private var inFlightPreloads: Set<String> = []
    @ObservationIgnored private let attemptedScrapeKey = "yanbook.attemptedCoverScrapeIds.v2"

    init() {
        self.customFonts = fontManager.fonts
        self.settings = storage.loadSettings()
        self.searchHistory = storage.loadSearchHistory()
        self.readingStats = storage.loadReadingStats()
        self.syncConfig = storage.loadSyncConfig()

        if let savedBooks = storage.loadBooks() {
            var migratedBooks = savedBooks.sorted { $0.lastReadDate > $1.lastReadDate }
            var didMigrateCoverPaths = false
            for idx in migratedBooks.indices {
                let bookId = migratedBooks[idx].id
                // Migrate legacy absolute `file://.../Covers/...` URLs (which break after iOS re-sign / container UUID rotation)
                // to stable `localcover://<safeId>.jpg` references whenever the local cover exists on disk.
                if storage.localCoverURL(for: bookId) != nil {
                    let current = migratedBooks[idx].coverUrl ?? ""
                    if !current.hasPrefix(StorageManager.localCoverScheme) {
                        migratedBooks[idx].coverUrl = storage.localCoverReference(for: bookId)
                        didMigrateCoverPaths = true
                    }
                }
            }
            self.books = migratedBooks
            if didMigrateCoverPaths {
                storage.saveBooks(self.books)
            }
        } else {
            self.books = [DemoContentProvider.demoBook()]
            storage.saveBooks(self.books)
        }

        if let savedSources = storage.loadSources() {
            self.sources = savedSources
        } else {
            self.sources = DemoContentProvider.sampleSources()
            storage.saveSources(self.sources)
        }
        rebuildSourceCaches()

        // Sequentially scrape Douban covers in background only for books not yet attempted
        let attempted = Set(UserDefaults.standard.stringArray(forKey: attemptedScrapeKey) ?? [])
        let booksToScrape = self.books.filter {
            !$0.isDemoBook && storage.localCoverURL(for: $0.id) == nil && !attempted.contains($0.id)
        }
        if !booksToScrape.isEmpty {
            Task(priority: .background) { [weak self] in
                guard let self else { return }
                for book in booksToScrape {
                    await self.performDoubanCoverScrape(for: book)
                }
            }
        }
    }

    // MARK: - Settings

    func updateSettings(_ mutate: (inout ReaderSettings) -> Void) {
        mutate(&settings)
        pendingSettingsSaveTask?.cancel()
        pendingSettingsSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            self.storage.saveSettings(self.settings)
        }
    }

    // MARK: - Search History

    func recordSearch(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll { $0 == trimmed }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > 15 {
            searchHistory = Array(searchHistory.prefix(15))
        }
        storage.saveSearchHistory(searchHistory)
    }

    func clearSearchHistory() {
        searchHistory = []
        storage.saveSearchHistory([])
    }

    // MARK: - Bookshelf

    func isOnBookshelf(bookUrl: String, name: String, author: String) -> Bool {
        books.contains { $0.bookUrl == bookUrl || ($0.name == name && $0.author == author) }
    }

    func bookshelfBook(matching bookUrl: String, name: String, author: String) -> BookshelfBook? {
        books.first { $0.bookUrl == bookUrl || ($0.name == name && $0.author == author) }
    }

    func addToBookshelf(_ book: BookshelfBook) {
        let targetBook: BookshelfBook
        if let idx = books.firstIndex(where: { $0.id == book.id || $0.bookUrl == book.bookUrl }) {
            books[idx] = book
            targetBook = books[idx]
        } else {
            books.insert(book, at: 0)
            targetBook = book
        }
        sortAndSaveBooks()

        if !targetBook.isDemoBook && storage.localCoverURL(for: targetBook.id) == nil {
            scheduleDoubanCoverScrape(for: targetBook)
        }
    }

    private func scheduleDoubanCoverScrape(for book: BookshelfBook) {
        Task(priority: .background) { [weak self] in
            await self?.performDoubanCoverScrape(for: book)
        }
    }

    func resolvedSourceType(for book: BookshelfBook) -> Int {
        if book.sourceType != 0 {
            return book.sourceType
        }
        return source(for: book.sourceUrl)?.bookSourceType ?? 0
    }

    func isComicBook(_ book: BookshelfBook) -> Bool {
        resolvedSourceType(for: book) == 2
    }

    func manuallyScrapeCover(for bookId: String) async -> Bool {
        guard let book = books.first(where: { $0.id == bookId }) else { return false }
        guard let data = await DoubanCoverScraper.shared.fetchCoverData(
            bookId: bookId,
            title: book.name,
            author: book.author
        ) else { return false }
        guard storage.saveCoverImage(data, for: bookId) != nil,
              let idx = books.firstIndex(where: { $0.id == bookId }) else { return false }

        if let oldUrl = books[idx].coverUrl {
            RemoteImageLoader.shared.invalidate(urlString: oldUrl)
        }
        let stampedRef = storage.localCoverReference(for: bookId, version: Int(Date().timeIntervalSince1970))
        RemoteImageLoader.shared.invalidate(urlString: storage.localCoverReference(for: bookId))
        RemoteImageLoader.shared.invalidate(urlString: stampedRef)
        books[idx].coverUrl = stampedRef
        storage.saveBooks(books)
        return true
    }

    private func performDoubanCoverScrape(for book: BookshelfBook) async {
        let bookId = book.id
        guard let data = await DoubanCoverScraper.shared.fetchCoverData(
            bookId: bookId,
            title: book.name,
            author: book.author
        ) else { return }
        guard storage.saveCoverImage(data, for: bookId) != nil,
              let idx = books.firstIndex(where: { $0.id == bookId }) else { return }

        var attempted = Set(UserDefaults.standard.stringArray(forKey: attemptedScrapeKey) ?? [])
        attempted.insert(bookId)
        UserDefaults.standard.set(Array(attempted), forKey: attemptedScrapeKey)

        if let oldUrl = books[idx].coverUrl {
            RemoteImageLoader.shared.invalidate(urlString: oldUrl)
        }
        let stampedRef = storage.localCoverReference(for: bookId, version: Int(Date().timeIntervalSince1970))
        RemoteImageLoader.shared.invalidate(urlString: storage.localCoverReference(for: bookId))
        RemoteImageLoader.shared.invalidate(urlString: stampedRef)
        books[idx].coverUrl = stampedRef
        storage.saveBooks(books)
    }

    func removeFromBookshelf(_ book: BookshelfBook) {
        books.removeAll { $0.id == book.id }
        storage.removeCache(for: book.id)
        storage.saveBooks(books)
    }

    func updateReadingProgress(bookId: String, chapterIndex: Int, charOffset: Int, immediate: Bool = false) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].currentChapterIndex = chapterIndex
        books[idx].currentCharOffset = charOffset
        books[idx].lastReadDate = Date()

        if immediate {
            flushBooksNow()
        } else {
            scheduleDebouncedBooksSave()
        }
    }

    func flushBooksNow() {
        pendingBooksSaveTask?.cancel()
        pendingBooksSaveTask = nil
        sortAndSaveBooks()
    }

    private func scheduleDebouncedBooksSave() {
        pendingBooksSaveTask?.cancel()
        pendingBooksSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8.0))
            guard !Task.isCancelled, let self else { return }
            self.sortAndSaveBooks()
        }
    }

    func updateChapters(bookId: String, chapters: [ChapterInfo]) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].chapters = chapters
        books[idx].lastChapterTitle = chapters.last?.title
        storage.saveBooks(books)
    }

    // MARK: - Bookmarks

    func toggleBookmark(
        bookId: String,
        chapterIndex: Int,
        chapterTitle: String,
        pageRange: NSRange,
        excerpt: String
    ) -> Bool {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return false }
        if let existingIdx = books[idx].bookmarks.firstIndex(where: {
            $0.chapterIndex == chapterIndex &&
            $0.charOffset >= pageRange.location &&
            $0.charOffset < max(pageRange.location + 1, NSMaxRange(pageRange))
        }) {
            books[idx].bookmarks.remove(at: existingIdx)
            storage.saveBooks(books)
            return false
        } else {
            let cleanExcerpt = excerpt
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bookmark = BookBookmark(
                chapterIndex: chapterIndex,
                chapterTitle: chapterTitle,
                charOffset: pageRange.location,
                excerpt: String(cleanExcerpt.prefix(48))
            )
            books[idx].bookmarks.insert(bookmark, at: 0)
            storage.saveBooks(books)
            return true
        }
    }

    func removeBookmark(bookId: String, bookmarkId: String) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].bookmarks.removeAll { $0.id == bookmarkId }
        storage.saveBooks(books)
    }

    func hasBookmark(bookId: String, chapterIndex: Int, pageRange: NSRange) -> Bool {
        guard let book = books.first(where: { $0.id == bookId }) else { return false }
        return book.bookmarks.contains {
            $0.chapterIndex == chapterIndex &&
            $0.charOffset >= pageRange.location &&
            $0.charOffset < max(pageRange.location + 1, NSMaxRange(pageRange))
        }
    }

    // MARK: - Per-Book Text Filter / Replace Rules

    func upsertTextFilterRule(bookId: String, rule: BookTextFilterRule) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let trimmedPattern = rule.pattern.trimmingCharacters(in: .newlines)
        guard !trimmedPattern.isEmpty else { return }
        var normalized = rule
        normalized.pattern = trimmedPattern

        if let existingIdx = books[idx].textFilterRules.firstIndex(where: { $0.id == normalized.id }) {
            books[idx].textFilterRules[existingIdx] = normalized
        } else if let samePatternIdx = books[idx].textFilterRules.firstIndex(where: {
            $0.pattern == normalized.pattern && $0.isRegex == normalized.isRegex
        }) {
            books[idx].textFilterRules[samePatternIdx].replacement = normalized.replacement
            books[idx].textFilterRules[samePatternIdx].isEnabled = true
        } else {
            books[idx].textFilterRules.insert(normalized, at: 0)
        }
        storage.saveBooks(books)
    }

    func toggleTextFilterRule(bookId: String, ruleId: String) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }),
              let rIdx = books[idx].textFilterRules.firstIndex(where: { $0.id == ruleId }) else { return }
        books[idx].textFilterRules[rIdx].isEnabled.toggle()
        storage.saveBooks(books)
    }

    func removeTextFilterRule(bookId: String, ruleId: String) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].textFilterRules.removeAll { $0.id == ruleId }
        storage.saveBooks(books)
    }

    func clearTextFilterRules(bookId: String) {
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        books[idx].textFilterRules.removeAll()
        storage.saveBooks(books)
    }

    func switchSource(for bookId: String, to result: SearchBookResult) async throws {
        guard books.contains(where: { $0.id == bookId }),
              let source = source(for: result.sourceUrl) else {
            throw BookSourceError.missingRule("未找到目标书源")
        }
        let detail = try await service.fetchBookDetail(
            bookUrl: result.bookUrl,
            source: source,
            fallbackName: result.name,
            fallbackAuthor: result.author
        )
        let chapters = try await service.fetchChapterList(tocUrl: detail.tocUrl, source: source)

        // Re-resolve index after async awaits to prevent out-of-bounds crash if book was removed
        guard let idx = books.firstIndex(where: { $0.id == bookId }) else { return }
        let currentTitle = books[idx].currentChapterTitle
        let newChapterIdx = chapters.firstIndex(where: { $0.title == currentTitle })
            ?? min(books[idx].currentChapterIndex, max(0, chapters.count - 1))

        books[idx].sourceUrl = source.bookSourceUrl
        books[idx].sourceName = source.bookSourceName
        books[idx].sourceType = source.bookSourceType
        books[idx].bookUrl = detail.bookUrl
        books[idx].tocUrl = detail.tocUrl
        books[idx].chapters = chapters
        books[idx].lastChapterTitle = chapters.last?.title
        books[idx].currentChapterIndex = newChapterIdx
        books[idx].currentCharOffset = 0
        storage.removeCache(for: bookId)
        storage.saveBooks(books)
    }

    func refreshBookshelf() async {
        let currentBooks = books
        let booksMissingCover = currentBooks.filter { book in
            guard !book.isDemoBook else { return false }
            if storage.localCoverURL(for: book.id) != nil { return false }
            return true
        }
        let onlineBooks = currentBooks.filter { !$0.isDemoBook && !$0.isLocalBook }

        // Run cover scraping and online chapter-list refresh concurrently so slow book sources
        // never block or cancel cover scraping on pull-to-refresh.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                for book in booksMissingCover {
                    if Task.isCancelled { break }
                    _ = await self.manuallyScrapeCover(for: book.id)
                }
            }
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                for book in onlineBooks {
                    if Task.isCancelled { break }
                    guard let source = self.source(for: book.sourceUrl) else { continue }
                    if let chapters = try? await self.service.fetchChapterList(tocUrl: book.tocUrl, source: source),
                       !chapters.isEmpty {
                        self.updateChapters(bookId: book.id, chapters: chapters)
                    }
                }
            }
        }
    }

    @discardableResult
    func importLocalTXT(from url: URL) async throws -> BookshelfBook {
        try await importLocalBook(from: url)
    }

    @discardableResult
    func importLocalBook(from url: URL) async throws -> BookshelfBook {
        let storageRef = storage
        let book = try await Task.detached(priority: .userInitiated) {
            try LocalBookImporter.importBook(from: url, storage: storageRef)
        }.value
        addToBookshelf(book)
        return book
    }

    @discardableResult
    func importLocalBook(data: Data, fileName: String, webDAVRemotePath: String? = nil) async throws -> BookshelfBook {
        let storageRef = storage
        var book = try await Task.detached(priority: .userInitiated) {
            try LocalBookImporter.importBook(data: data, fileName: fileName, storage: storageRef)
        }.value
        book.webDAVRemotePath = webDAVRemotePath
        addToBookshelf(book)
        return book
    }

    private func sortAndSaveBooks() {
        books.sort { $0.lastReadDate > $1.lastReadDate }
        storage.saveBooks(books)
    }

    // MARK: - Chapter Content Loading & Preloading

    func loadChapterContent(book: BookshelfBook, chapterIndex: Int, forceRefresh: Bool = false) async throws -> ChapterContent {
        guard book.chapters.indices.contains(chapterIndex) else {
            throw BookSourceError.parseFailure("章节索引越界")
        }
        let chapter = book.chapters[chapterIndex]

        if book.isDemoBook, let demoBody = DemoContentProvider.demoChapterBody(at: chapterIndex) {
            return ChapterContent(title: chapter.title, body: demoBody, chapterUrl: chapter.url)
        }

        if !forceRefresh, let cached = storage.loadCachedChapter(bookId: book.id, chapterIndex: chapterIndex) {
            return ChapterContent(title: chapter.title, body: cached, chapterUrl: chapter.url)
        }

        guard let source = source(for: book.sourceUrl) else {
            throw BookSourceError.missingRule("未找到对应书源：\(book.sourceName)")
        }

        let content = try await service.fetchChapterContent(
            chapterUrl: chapter.url,
            title: chapter.title,
            source: source
        )
        storage.saveCachedChapter(content.body, bookId: book.id, chapterIndex: chapterIndex)
        return content
    }

    func preloadChapter(book: BookshelfBook, chapterIndex: Int) {
        let key = "\(book.id)#\(chapterIndex)"
        guard !book.isDemoBook,
              !book.isLocalBook,
              book.chapters.indices.contains(chapterIndex),
              !inFlightPreloads.contains(key),
              !storage.isChapterCached(bookId: book.id, chapterIndex: chapterIndex) else { return }
        inFlightPreloads.insert(key)
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            _ = try? await self.loadChapterContent(book: book, chapterIndex: chapterIndex)
            await MainActor.run {
                self.inFlightPreloads.remove(key)
            }
        }
    }

    // MARK: - Book Sources Management

    var enabledSources: [BookSource] {
        sources.filter { $0.enabled }
    }

    func source(for url: String) -> BookSource? {
        if let idx = sourceIndexByUrl[url], sources.indices.contains(idx) {
            return sources[idx]
        }
        return sources.first { $0.bookSourceUrl == url }
    }

    private func rebuildSourceCaches() {
        var indexMap: [String: Int] = [:]
        indexMap.reserveCapacity(sources.count)
        var groupsSet = Set<String>()
        var enabledCount = 0
        var searchAll = 0
        var searchNovel = 0
        var searchComic = 0
        for (idx, s) in sources.enumerated() {
            indexMap[s.bookSourceUrl] = idx
            if s.enabled {
                enabledCount += 1
                if s.bookSourceUrl != DemoContentProvider.demoSourceUrl && (s.searchUrl?.isEmpty == false) {
                    searchAll += 1
                    if s.bookSourceType == 0 { searchNovel += 1 }
                    else if s.bookSourceType == 2 { searchComic += 1 }
                }
            }
            if let rawGroup = s.bookSourceGroup, !rawGroup.isEmpty {
                for g in s.groups { groupsSet.insert(g) }
            }
        }
        sourceIndexByUrl = indexMap
        enabledSourceCount = enabledCount
        searchableAllCount = searchAll
        searchableNovelCount = searchNovel
        searchableComicCount = searchComic
        sourceGroups = groupsSet.sorted()
        sourcesRevision &+= 1
    }

    private func scheduleDebouncedSourcesSave() {
        pendingSourcesSaveTask?.cancel()
        pendingSourcesSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self else { return }
            self.storage.saveSources(self.sources)
        }
    }

    @discardableResult
    func importSources(from data: Data) throws -> SourceImportReport {
        let report = try SourceImporter.importData(data)
        mergeSources(report.sources)
        return report
    }

    @discardableResult
    func importSources(fromText text: String) throws -> SourceImportReport {
        let report = try SourceImporter.importText(text)
        mergeSources(report.sources)
        return report
    }

    @discardableResult
    func importSourcesAsync(from data: Data) async throws -> SourceImportReport {
        let report = try await Task.detached(priority: .userInitiated) {
            try SourceImporter.importData(data)
        }.value
        mergeSources(report.sources)
        return report
    }

    @discardableResult
    func importSourcesAsync(fromText text: String) async throws -> SourceImportReport {
        let report = try await Task.detached(priority: .userInitiated) {
            try SourceImporter.importText(text)
        }.value
        mergeSources(report.sources)
        return report
    }

    @discardableResult
    func importSources(fromURLString urlString: String) async throws -> SourceImportReport {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            throw BookSourceError.invalidURL(trimmed)
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        return try await importSourcesAsync(from: data)
    }

    func mergeSources(_ incoming: [BookSource]) {
        guard !incoming.isEmpty else { return }
        var updated = sources
        var indexByUrl: [String: Int] = [:]
        indexByUrl.reserveCapacity(updated.count + incoming.count)
        for (idx, existing) in updated.enumerated() {
            indexByUrl[existing.bookSourceUrl] = idx
        }
        for item in incoming {
            if let idx = indexByUrl[item.bookSourceUrl] {
                updated[idx] = item
            } else {
                indexByUrl[item.bookSourceUrl] = updated.count
                updated.append(item)
            }
        }
        sources = updated
        rebuildSourceCaches()
        pendingSourcesSaveTask?.cancel()
        storage.saveSources(updated)
    }

    func upsertSource(_ source: BookSource) {
        mergeSources([source])
    }

    func toggleSource(_ source: BookSource) {
        toggleSource(url: source.bookSourceUrl)
    }

    func toggleSource(url: String) {
        guard let idx = sourceIndexByUrl[url], sources.indices.contains(idx) else { return }
        sources[idx].enabled.toggle()
        let delta = sources[idx].enabled ? 1 : -1
        enabledSourceCount += delta
        if sources[idx].bookSourceUrl != DemoContentProvider.demoSourceUrl && (sources[idx].searchUrl?.isEmpty == false) {
            searchableAllCount += delta
            if sources[idx].bookSourceType == 0 { searchableNovelCount += delta }
            else if sources[idx].bookSourceType == 2 { searchableComicCount += delta }
        }
        scheduleDebouncedSourcesSave()
    }

    func setAllSourcesEnabled(_ enabled: Bool) {
        var updated = sources
        for idx in updated.indices {
            updated[idx].enabled = enabled
        }
        sources = updated
        rebuildSourceCaches()
        pendingSourcesSaveTask?.cancel()
        storage.saveSources(updated)
    }

    func setSourcesEnabled(_ targetUrls: Set<String>, enabled: Bool) {
        guard !targetUrls.isEmpty else { return }
        var updated = sources
        for idx in updated.indices where targetUrls.contains(updated[idx].bookSourceUrl) {
            updated[idx].enabled = enabled
        }
        sources = updated
        rebuildSourceCaches()
        pendingSourcesSaveTask?.cancel()
        storage.saveSources(updated)
    }

    func respondTime(for sourceUrl: String) -> Int64 {
        respondTimesByUrl[sourceUrl] ?? source(for: sourceUrl)?.respondTime ?? 180_000
    }

    func updateSourceRespondTime(sourceUrl: String, elapsedMs: Int64) {
        // Non-observed update so concurrent search never triggers 2,000+ SwiftUI redraws
        respondTimesByUrl[sourceUrl] = elapsedMs
    }

    func deleteSources(_ toDelete: [BookSource]) {
        deleteSources(urls: Set(toDelete.map(\.bookSourceUrl)))
    }

    func deleteSources(urls: Set<String>) {
        guard !urls.isEmpty else { return }
        sources.removeAll { urls.contains($0.bookSourceUrl) }
        rebuildSourceCaches()
        pendingSourcesSaveTask?.cancel()
        storage.saveSources(sources)
    }

    /// Exports all sources (or those matching `urls`) as a Legado 3.0 UTF-8 JSON file in the temp directory.
    func exportSourcesFile(urls: Set<String>? = nil) async throws -> URL {
        let targets: [BookSource]
        if let urls {
            targets = sources.filter { urls.contains($0.bookSourceUrl) }
        } else {
            targets = sources
        }
        guard !targets.isEmpty else {
            throw BookSourceError.parseFailure("没有可导出的书源")
        }

        return try await Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let data = try encoder.encode(targets)

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let fileName = "YanBook-Sources-\(targets.count)-\(stamp).json"
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        }.value
    }

    func clearChapterCache() {
        storage.clearAllCache()
    }

    func cachedChapterStats(for bookId: String) -> (count: Int, bytes: Int64) {
        storage.cachedChapterStats(for: bookId)
    }

    func isChapterCached(bookId: String, chapterIndex: Int) -> Bool {
        storage.isChapterCached(bookId: bookId, chapterIndex: chapterIndex)
    }

    func clearChapterCache(for bookId: String) {
        storage.removeChapterCacheOnly(for: bookId)
    }

    // MARK: - Reading Statistics

    func recordReadingSession(bookId: String, seconds: Int) {
        guard seconds >= 2 else { return }
        // Cap single uninterrupted chunk to 2 hours to avoid skewed stats if device clock jumped
        let clamped = min(seconds, 7200)
        let todayKey = ReadingStats.dayKey()
        readingStats.dailySeconds[todayKey, default: 0] += clamped
        readingStats.bookSeconds[bookId, default: 0] += clamped
        storage.saveReadingStats(readingStats)
    }

    func recordChapterRead() {
        readingStats.totalChaptersRead += 1
        storage.saveReadingStats(readingStats)
    }

    func resetReadingStats() {
        readingStats = ReadingStats()
        storage.saveReadingStats(readingStats)
    }

    // MARK: - Full Configuration Backup & Restore

    struct FullBackupPayload: Codable {
        var version: Int
        var exportedAt: Date
        var settings: ReaderSettings?
        var books: [BookshelfBook]?
        var sources: [BookSource]?
        var readingStats: ReadingStats?
        var searchHistory: [String]?

        init(
            version: Int = 1,
            exportedAt: Date = Date(),
            settings: ReaderSettings?,
            books: [BookshelfBook]?,
            sources: [BookSource]?,
            readingStats: ReadingStats?,
            searchHistory: [String]?
        ) {
            self.version = version
            self.exportedAt = exportedAt
            self.settings = settings
            self.books = books
            self.sources = sources
            self.readingStats = readingStats
            self.searchHistory = searchHistory
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            exportedAt = (try? c.decodeIfPresent(Date.self, forKey: .exportedAt)) ?? Date()
            settings = try? c.decodeIfPresent(ReaderSettings.self, forKey: .settings)
            books = try? c.decodeIfPresent([BookshelfBook].self, forKey: .books)
            sources = try? c.decodeIfPresent([BookSource].self, forKey: .sources)
            readingStats = try? c.decodeIfPresent(ReadingStats.self, forKey: .readingStats)
            searchHistory = try? c.decodeIfPresent([String].self, forKey: .searchHistory)
        }
    }

    struct BackupRestoreSummary {
        let booksCount: Int
        let sourcesCount: Int
        let restoredSettings: Bool
        let restoredStatsDays: Int
    }

    func exportFullBackupFile() async throws -> URL {
        let payload = FullBackupPayload(
            settings: settings,
            books: books,
            sources: sources,
            readingStats: readingStats,
            searchHistory: searchHistory
        )

        return try await Task.detached(priority: .userInitiated) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let data = try encoder.encode(payload)

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("YanBook-Backup-\(stamp).json")
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        }.value
    }

    func importFullBackup(from data: Data) async throws -> BackupRestoreSummary {
        let payload = try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(FullBackupPayload.self, from: data)
        }.value

        guard payload.settings != nil || payload.books != nil || payload.sources != nil || payload.readingStats != nil else {
            throw BookSourceError.unsupportedFormat("该文件不是有效的砚书配置备份文件")
        }

        var restoredSettings = false
        if let newSettings = payload.settings {
            pendingSettingsSaveTask?.cancel()
            settings = newSettings
            storage.saveSettings(newSettings)
            restoredSettings = true
        }

        var importedBooksCount = 0
        if let incomingBooks = payload.books {
            importedBooksCount = incomingBooks.count
            var updatedBooks = books
            for incoming in incomingBooks {
                if let idx = updatedBooks.firstIndex(where: { $0.id == incoming.id || $0.bookUrl == incoming.bookUrl }) {
                    updatedBooks[idx] = incoming
                } else {
                    updatedBooks.append(incoming)
                }
            }
            books = updatedBooks.sorted { $0.lastReadDate > $1.lastReadDate }
            pendingBooksSaveTask?.cancel()
            storage.saveBooks(books)
        }

        var importedSourcesCount = 0
        if let incomingSources = payload.sources {
            importedSourcesCount = incomingSources.count
            mergeSources(incomingSources)
        }

        var restoredStatsDays = 0
        if let incomingStats = payload.readingStats {
            for (day, sec) in incomingStats.dailySeconds {
                readingStats.dailySeconds[day] = max(readingStats.dailySeconds[day] ?? 0, sec)
            }
            for (bid, sec) in incomingStats.bookSeconds {
                readingStats.bookSeconds[bid] = max(readingStats.bookSeconds[bid] ?? 0, sec)
            }
            readingStats.totalChaptersRead = max(readingStats.totalChaptersRead, incomingStats.totalChaptersRead)
            restoredStatsDays = incomingStats.dailySeconds.values.filter { $0 > 0 }.count
            storage.saveReadingStats(readingStats)
        }

        if let incomingHistory = payload.searchHistory, !incomingHistory.isEmpty {
            var merged = searchHistory
            for term in incomingHistory where !merged.contains(term) {
                merged.append(term)
            }
            searchHistory = Array(merged.prefix(15))
            storage.saveSearchHistory(searchHistory)
        }

        return BackupRestoreSummary(
            booksCount: importedBooksCount,
            sourcesCount: importedSourcesCount,
            restoredSettings: restoredSettings,
            restoredStatsDays: restoredStatsDays
        )
    }

    // MARK: - Cross-Device Sync (Jianguoyun WebDAV + KOReader KOSync)

    func updateSyncConfig(_ mutate: (inout SyncConfig) -> Void) {
        mutate(&syncConfig)
        storage.saveSyncConfig(syncConfig)
    }

    func pushBookToWebDAV(bookId: String) async throws -> String {
        guard syncConfig.webDAV.isConfigured else {
            throw WebDAVError.invalidConfiguration
        }
        guard let book = books.first(where: { $0.id == bookId }) else {
            throw BookSourceError.parseFailure("未找到指定书籍")
        }
        let storageRef = storage
        let payload = try await Task.detached(priority: .userInitiated) {
            try LocalBookImporter.prepareExportPayload(for: book, storage: storageRef)
        }.value

        let remotePath = try await WebDAVSyncService.shared.uploadFile(
            data: payload.data,
            fileName: payload.fileName,
            config: syncConfig.webDAV
        )

        if let idx = books.firstIndex(where: { $0.id == bookId }) {
            books[idx].localFileName = payload.fileName
            books[idx].localFileSize = Int64(payload.data.count)
            books[idx].koSyncPartialMD5 = payload.partialMD5
            books[idx].webDAVRemotePath = remotePath
            if !payload.chapterCharCounts.isEmpty {
                books[idx].chapterCharCounts = payload.chapterCharCounts
            }
            storage.saveBooks(books)
        }
        return "已上传《\(payload.fileName)》（\(payload.exportedChapterCount) 章）至坚果云 \(remotePath)"
    }

    @discardableResult
    func pullBookFromWebDAV(_ item: WebDAVRemoteItem) async throws -> BookshelfBook {
        guard syncConfig.webDAV.isConfigured else {
            throw WebDAVError.invalidConfiguration
        }
        let data = try await WebDAVSyncService.shared.downloadFile(
            remotePath: item.remotePath,
            config: syncConfig.webDAV
        )
        return try await importLocalBook(
            data: data,
            fileName: item.name,
            webDAVRemotePath: item.remotePath
        )
    }

    struct ResolvedWebDAVProgress: Sendable, Equatable {
        let chapterIndex: Int
        let charOffset: Int
        let chapterTitle: String
        let percent: Int
        let sourceLabel: String
    }

    func pushWebDAVProgress(
        bookId: String,
        chapterIndex: Int,
        chapterTitle: String,
        charOffset: Int,
        page: Int = 0,
        pageCount: Int = 1
    ) async throws -> Int {
        guard syncConfig.webDAV.isConfigured else {
            throw WebDAVError.invalidConfiguration
        }
        guard let book = books.first(where: { $0.id == bookId }) else {
            throw BookSourceError.parseFailure("未找到指定书籍")
        }

        let record = WebDAVSyncService.BookProgressRecord(
            name: book.name,
            author: book.author,
            durChapterIndex: chapterIndex,
            durChapterTitle: chapterTitle,
            durChapterPos: max(0, charOffset)
        )
        try await WebDAVSyncService.shared.pushBookProgress(record, config: syncConfig.webDAV)
        return Int((Double(chapterIndex + 1) / Double(max(1, book.chapters.count)) * 100.0).rounded())
    }

    func pullWebDAVProgress(bookId: String) async throws -> ResolvedWebDAVProgress? {
        guard syncConfig.webDAV.isConfigured else {
            throw WebDAVError.invalidConfiguration
        }
        guard let book = books.first(where: { $0.id == bookId }) else {
            throw BookSourceError.parseFailure("未找到指定书籍")
        }

        guard let record = try await WebDAVSyncService.shared.pullBookProgress(
            bookName: book.name,
            author: book.author,
            config: syncConfig.webDAV
        ) else {
            return nil
        }

        let target = WebDAVSyncService.resolveChapterPosition(for: record, in: book)
        let safeIdx = min(max(0, target.chapterIndex), max(0, book.chapters.count - 1))
        let title = book.chapters.indices.contains(safeIdx) ? book.chapters[safeIdx].title : record.durChapterTitle
        let pct = Int((Double(safeIdx + 1) / Double(max(1, book.chapters.count)) * 100.0).rounded())
        return ResolvedWebDAVProgress(
            chapterIndex: safeIdx,
            charOffset: target.charOffset,
            chapterTitle: title,
            percent: pct,
            sourceLabel: "坚果云 bookProgress"
        )
    }

    func pushKOSyncProgress(bookId: String, chapterIndex: Int, charOffset: Int) async throws -> Double {
        guard syncConfig.koSync.isConfigured else {
            throw KOSyncError.invalidConfiguration
        }
        guard let book = books.first(where: { $0.id == bookId }) else {
            throw BookSourceError.parseFailure("未找到指定书籍")
        }
        guard let docId = KOSyncProgressMapper.documentIdentifier(
            for: book,
            mode: syncConfig.koSync.hashMode,
            storage: storage
        ) else {
            throw KOSyncError.missingDocumentIdentifier
        }
        let pct = KOSyncProgressMapper.computePercentage(
            book: book,
            chapterIndex: chapterIndex,
            charOffset: charOffset,
            storage: storage
        )
        let progressTag = KOSyncProgressMapper.buildProgressToken(
            book: book,
            chapterIndex: chapterIndex,
            charOffset: charOffset
        )
        try await KOSyncService.shared.pushProgress(
            document: docId,
            progress: progressTag,
            percentage: pct,
            config: syncConfig.koSync
        )
        return pct
    }

    func pullKOSyncProgress(bookId: String) async throws -> KOSyncRemoteProgress? {
        guard syncConfig.koSync.isConfigured else {
            throw KOSyncError.invalidConfiguration
        }
        guard let book = books.first(where: { $0.id == bookId }) else {
            throw BookSourceError.parseFailure("未找到指定书籍")
        }
        guard let docId = KOSyncProgressMapper.documentIdentifier(
            for: book,
            mode: syncConfig.koSync.hashMode,
            storage: storage
        ) else {
            throw KOSyncError.missingDocumentIdentifier
        }
        return try await KOSyncService.shared.pullProgress(
            document: docId,
            config: syncConfig.koSync
        )
    }

    // MARK: - Custom Fonts

    @discardableResult
    func importCustomFont(from url: URL) throws -> CustomFontRecord {
        let record = try fontManager.importFont(from: url)
        customFonts = fontManager.fonts
        updateSettings { $0.customFontPostScriptName = record.postScriptName }
        return record
    }

    func deleteCustomFont(_ record: CustomFontRecord) {
        fontManager.deleteFont(record)
        customFonts = fontManager.fonts
        if settings.customFontPostScriptName == record.postScriptName {
            updateSettings { $0.customFontPostScriptName = nil }
        }
    }
}
