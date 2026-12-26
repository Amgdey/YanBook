import Foundation
import BookSourceEngine

struct BookBookmark: Codable, Identifiable, Hashable {
    var id: String
    var chapterIndex: Int
    var chapterTitle: String
    var charOffset: Int
    var excerpt: String
    var createdAt: Date

    init(
        id: String = UUID().uuidString,
        chapterIndex: Int,
        chapterTitle: String,
        charOffset: Int,
        excerpt: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.charOffset = charOffset
        self.excerpt = excerpt
        self.createdAt = createdAt
    }
}

struct BookTextFilterRule: Codable, Identifiable, Hashable {
    var id: String
    var pattern: String
    var replacement: String
    var isRegex: Bool
    var isEnabled: Bool
    var createdAt: Date

    init(
        id: String = UUID().uuidString,
        pattern: String,
        replacement: String = "",
        isRegex: Bool = false,
        isEnabled: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    var isDeletion: Bool {
        replacement.isEmpty
    }
}

enum BookTextFilterEngine {
    /// Applies all enabled per-book filter/replacement rules to chapter body text (non-destructive).
    static func apply(rules: [BookTextFilterRule], to rawBody: String) -> String {
        let cleaned = TextSanitizer.clean(rawBody)
        let activeRules = rules.filter { $0.isEnabled && !$0.pattern.isEmpty }
        guard !activeRules.isEmpty else { return cleaned }

        var text = cleaned
        for rule in activeRules {
            if rule.isRegex {
                if let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.anchorsMatchLines]) {
                    let range = NSRange(text.startIndex..<text.endIndex, in: text)
                    text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: rule.replacement)
                }
            } else {
                text = text.replacingOccurrences(of: rule.pattern, with: rule.replacement)
            }
        }

        let lines = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// Returns number of matches in the given text, or `-1` if `isRegex` is true and the pattern is invalid.
    static func matchCount(pattern: String, isRegex: Bool, in rawBody: String) -> Int {
        guard !pattern.isEmpty else { return 0 }
        let cleaned = TextSanitizer.clean(rawBody)
        if isRegex {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
                return -1
            }
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            return regex.numberOfMatches(in: cleaned, range: range)
        } else {
            var count = 0
            var searchRange = cleaned.startIndex..<cleaned.endIndex
            while let found = cleaned.range(of: pattern, range: searchRange) {
                count += 1
                searchRange = found.upperBound..<cleaned.endIndex
            }
            return count
        }
    }
}

struct BookshelfBook: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var author: String
    var intro: String?
    var kind: String?
    var coverUrl: String?
    var bookUrl: String
    var tocUrl: String
    var sourceUrl: String
    var sourceName: String
    var sourceType: Int
    var lastChapterTitle: String?
    var chapters: [ChapterInfo]
    var bookmarks: [BookBookmark]
    var textFilterRules: [BookTextFilterRule]

    /// Current reading position
    var currentChapterIndex: Int
    var currentCharOffset: Int
    var lastReadDate: Date
    var addedDate: Date
    var isDemoBook: Bool

    /// Cross-device sync metadata (Jianguoyun WebDAV + KOReader KOSync)
    var localFileName: String?
    var localFileSize: Int64?
    var koSyncPartialMD5: String?
    var webDAVRemotePath: String?
    var chapterCharCounts: [Int]
    var chapterSpineIndices: [Int]

    init(
        id: String = UUID().uuidString,
        name: String,
        author: String,
        intro: String? = nil,
        kind: String? = nil,
        coverUrl: String? = nil,
        bookUrl: String,
        tocUrl: String,
        sourceUrl: String,
        sourceName: String,
        sourceType: Int = 0,
        lastChapterTitle: String? = nil,
        chapters: [ChapterInfo] = [],
        bookmarks: [BookBookmark] = [],
        textFilterRules: [BookTextFilterRule] = [],
        currentChapterIndex: Int = 0,
        currentCharOffset: Int = 0,
        lastReadDate: Date = Date(),
        addedDate: Date = Date(),
        isDemoBook: Bool = false,
        localFileName: String? = nil,
        localFileSize: Int64? = nil,
        koSyncPartialMD5: String? = nil,
        webDAVRemotePath: String? = nil,
        chapterCharCounts: [Int] = [],
        chapterSpineIndices: [Int] = []
    ) {
        self.id = id
        self.name = name
        self.author = author
        self.intro = intro
        self.kind = kind
        self.coverUrl = coverUrl
        self.bookUrl = bookUrl
        self.tocUrl = tocUrl
        self.sourceUrl = sourceUrl
        self.sourceName = sourceName
        self.sourceType = sourceType
        self.lastChapterTitle = lastChapterTitle
        self.chapters = chapters
        self.bookmarks = bookmarks
        self.textFilterRules = textFilterRules
        self.currentChapterIndex = currentChapterIndex
        self.currentCharOffset = currentCharOffset
        self.lastReadDate = lastReadDate
        self.addedDate = addedDate
        self.isDemoBook = isDemoBook
        self.localFileName = localFileName
        self.localFileSize = localFileSize
        self.koSyncPartialMD5 = koSyncPartialMD5
        self.webDAVRemotePath = webDAVRemotePath
        self.chapterCharCounts = chapterCharCounts
        self.chapterSpineIndices = chapterSpineIndices
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        author = try c.decode(String.self, forKey: .author)
        intro = try c.decodeIfPresent(String.self, forKey: .intro)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        coverUrl = try c.decodeIfPresent(String.self, forKey: .coverUrl)
        bookUrl = try c.decode(String.self, forKey: .bookUrl)
        tocUrl = try c.decode(String.self, forKey: .tocUrl)
        sourceUrl = try c.decode(String.self, forKey: .sourceUrl)
        sourceName = try c.decode(String.self, forKey: .sourceName)
        sourceType = (try? c.decodeIfPresent(Int.self, forKey: .sourceType)) ?? 0
        lastChapterTitle = try c.decodeIfPresent(String.self, forKey: .lastChapterTitle)
        chapters = (try? c.decodeIfPresent([ChapterInfo].self, forKey: .chapters)) ?? []
        bookmarks = (try? c.decodeIfPresent([BookBookmark].self, forKey: .bookmarks)) ?? []
        textFilterRules = (try? c.decodeIfPresent([BookTextFilterRule].self, forKey: .textFilterRules)) ?? []
        currentChapterIndex = (try? c.decodeIfPresent(Int.self, forKey: .currentChapterIndex)) ?? 0
        currentCharOffset = (try? c.decodeIfPresent(Int.self, forKey: .currentCharOffset)) ?? 0
        lastReadDate = (try? c.decodeIfPresent(Date.self, forKey: .lastReadDate)) ?? Date()
        addedDate = (try? c.decodeIfPresent(Date.self, forKey: .addedDate)) ?? Date()
        isDemoBook = (try? c.decodeIfPresent(Bool.self, forKey: .isDemoBook)) ?? false
        localFileName = try c.decodeIfPresent(String.self, forKey: .localFileName)
        localFileSize = try c.decodeIfPresent(Int64.self, forKey: .localFileSize)
        koSyncPartialMD5 = try c.decodeIfPresent(String.self, forKey: .koSyncPartialMD5)
        webDAVRemotePath = try c.decodeIfPresent(String.self, forKey: .webDAVRemotePath)
        chapterCharCounts = (try? c.decodeIfPresent([Int].self, forKey: .chapterCharCounts)) ?? []
        chapterSpineIndices = (try? c.decodeIfPresent([Int].self, forKey: .chapterSpineIndices)) ?? []
    }

    var isLocalBook: Bool {
        sourceUrl == LocalBookImporter.localSourceUrl || sourceUrl == LocalBookImporter.localEpubSourceUrl
    }

    var currentChapterTitle: String {
        guard chapters.indices.contains(currentChapterIndex) else {
            return "未开始阅读"
        }
        return chapters[currentChapterIndex].title
    }

    var progressRatio: Double {
        guard !chapters.isEmpty else { return 0 }
        return min(1.0, max(0.0, Double(currentChapterIndex + 1) / Double(chapters.count)))
    }

    var unreadCount: Int {
        max(0, chapters.count - 1 - currentChapterIndex)
    }
}
