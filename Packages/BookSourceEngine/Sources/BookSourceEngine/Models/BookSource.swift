import Foundation

/// Full Legado 3.0 compatible BookSource model.
/// Includes resilient JSON decoding for community sources that mix types (e.g., Int/Bool/String).
public struct BookSource: Codable, Identifiable, Hashable, Sendable {
    public var id: String { bookSourceUrl }

    public var bookSourceUrl: String
    public var bookSourceName: String
    public var bookSourceGroup: String?
    public var bookSourceType: Int
    public var bookUrlPattern: String?
    public var customOrder: Int
    public var enabled: Bool
    public var enabledExplore: Bool
    public var enabledCookieJar: Bool
    public var header: String?
    public var loginUrl: String?
    public var bookSourceComment: String?
    public var lastUpdateTime: Int64
    public var respondTime: Int64
    public var weight: Int
    public var exploreUrl: String?
    public var searchUrl: String?
    public var ruleExplore: ExploreRule?
    public var ruleSearch: SearchRule?
    public var ruleBookInfo: BookInfoRule?
    public var ruleToc: TocRule?
    public var ruleContent: ContentRule?

    public init(
        bookSourceUrl: String,
        bookSourceName: String,
        bookSourceGroup: String? = nil,
        bookSourceType: Int = 0,
        bookUrlPattern: String? = nil,
        customOrder: Int = 0,
        enabled: Bool = true,
        enabledExplore: Bool = true,
        enabledCookieJar: Bool = true,
        header: String? = nil,
        loginUrl: String? = nil,
        bookSourceComment: String? = nil,
        lastUpdateTime: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        respondTime: Int64 = 180000,
        weight: Int = 0,
        exploreUrl: String? = nil,
        searchUrl: String? = nil,
        ruleExplore: ExploreRule? = nil,
        ruleSearch: SearchRule? = nil,
        ruleBookInfo: BookInfoRule? = nil,
        ruleToc: TocRule? = nil,
        ruleContent: ContentRule? = nil
    ) {
        self.bookSourceUrl = bookSourceUrl
        self.bookSourceName = bookSourceName
        self.bookSourceGroup = bookSourceGroup
        self.bookSourceType = bookSourceType
        self.bookUrlPattern = bookUrlPattern
        self.customOrder = customOrder
        self.enabled = enabled
        self.enabledExplore = enabledExplore
        self.enabledCookieJar = enabledCookieJar
        self.header = header
        self.loginUrl = loginUrl
        self.bookSourceComment = bookSourceComment
        self.lastUpdateTime = lastUpdateTime
        self.respondTime = respondTime
        self.weight = weight
        self.exploreUrl = exploreUrl
        self.searchUrl = searchUrl
        self.ruleExplore = ruleExplore
        self.ruleSearch = ruleSearch
        self.ruleBookInfo = ruleBookInfo
        self.ruleToc = ruleToc
        self.ruleContent = ruleContent
    }

    enum CodingKeys: String, CodingKey {
        case bookSourceUrl, bookSourceName, bookSourceGroup, bookSourceType
        case bookUrlPattern, customOrder, enabled, enabledExplore, enabledCookieJar
        case header, loginUrl, bookSourceComment, lastUpdateTime, respondTime
        case weight, exploreUrl, searchUrl
        case ruleExplore, ruleSearch, ruleBookInfo, ruleToc, ruleContent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bookSourceUrl = (try? c.decode(String.self, forKey: .bookSourceUrl)) ?? ""
        self.bookSourceName = (try? c.decode(String.self, forKey: .bookSourceName)) ?? self.bookSourceUrl
        self.bookSourceGroup = try? c.decodeIfPresent(String.self, forKey: .bookSourceGroup)
        self.bookSourceType = c.decodeFlexibleInt(forKey: .bookSourceType) ?? 0
        self.bookUrlPattern = try? c.decodeIfPresent(String.self, forKey: .bookUrlPattern)
        self.customOrder = c.decodeFlexibleInt(forKey: .customOrder) ?? 0
        self.enabled = c.decodeFlexibleBool(forKey: .enabled) ?? true
        self.enabledExplore = c.decodeFlexibleBool(forKey: .enabledExplore) ?? true
        self.enabledCookieJar = c.decodeFlexibleBool(forKey: .enabledCookieJar) ?? true
        self.header = try? c.decodeIfPresent(String.self, forKey: .header)
        self.loginUrl = try? c.decodeIfPresent(String.self, forKey: .loginUrl)
        self.bookSourceComment = try? c.decodeIfPresent(String.self, forKey: .bookSourceComment)
        self.lastUpdateTime = c.decodeFlexibleInt64(forKey: .lastUpdateTime) ?? Int64(Date().timeIntervalSince1970 * 1000)
        self.respondTime = c.decodeFlexibleInt64(forKey: .respondTime) ?? 180000
        self.weight = c.decodeFlexibleInt(forKey: .weight) ?? 0
        self.exploreUrl = try? c.decodeIfPresent(String.self, forKey: .exploreUrl)
        self.searchUrl = try? c.decodeIfPresent(String.self, forKey: .searchUrl)
        self.ruleExplore = try? c.decodeIfPresent(ExploreRule.self, forKey: .ruleExplore)
        self.ruleSearch = try? c.decodeIfPresent(SearchRule.self, forKey: .ruleSearch)
        self.ruleBookInfo = try? c.decodeIfPresent(BookInfoRule.self, forKey: .ruleBookInfo)
        self.ruleToc = try? c.decodeIfPresent(TocRule.self, forKey: .ruleToc)
        self.ruleContent = try? c.decodeIfPresent(ContentRule.self, forKey: .ruleContent)
    }

    /// Groups parsed from comma/semicolon-separated `bookSourceGroup`.
    public var groups: [String] {
        guard let raw = bookSourceGroup, !raw.isEmpty else { return [] }
        return raw
            .components(separatedBy: CharacterSet(charactersIn: ",;，；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Parses optional JSON dictionary in `header`.
    public var parsedHeaders: [String: String] {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var result: [String: String] = [:]
        for (k, v) in dict {
            result[k] = "\(v)"
        }
        return result
    }
}

public struct SearchRule: Codable, Hashable, Sendable {
    public var checkKeyWord: String?
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var bookUrl: String?
    public var coverUrl: String?
    public var wordCount: String?

    public init(
        checkKeyWord: String? = nil,
        bookList: String? = nil,
        name: String? = nil,
        author: String? = nil,
        intro: String? = nil,
        kind: String? = nil,
        lastChapter: String? = nil,
        updateTime: String? = nil,
        bookUrl: String? = nil,
        coverUrl: String? = nil,
        wordCount: String? = nil
    ) {
        self.checkKeyWord = checkKeyWord
        self.bookList = bookList
        self.name = name
        self.author = author
        self.intro = intro
        self.kind = kind
        self.lastChapter = lastChapter
        self.updateTime = updateTime
        self.bookUrl = bookUrl
        self.coverUrl = coverUrl
        self.wordCount = wordCount
    }
}

public struct ExploreRule: Codable, Hashable, Sendable {
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var bookUrl: String?
    public var coverUrl: String?
    public var wordCount: String?

    public init(
        bookList: String? = nil,
        name: String? = nil,
        author: String? = nil,
        intro: String? = nil,
        kind: String? = nil,
        lastChapter: String? = nil,
        updateTime: String? = nil,
        bookUrl: String? = nil,
        coverUrl: String? = nil,
        wordCount: String? = nil
    ) {
        self.bookList = bookList
        self.name = name
        self.author = author
        self.intro = intro
        self.kind = kind
        self.lastChapter = lastChapter
        self.updateTime = updateTime
        self.bookUrl = bookUrl
        self.coverUrl = coverUrl
        self.wordCount = wordCount
    }
}

public struct BookInfoRule: Codable, Hashable, Sendable {
    public var `init`: String?
    public var name: String?
    public var author: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var coverUrl: String?
    public var tocUrl: String?
    public var wordCount: String?
    public var canReName: String?

    public init(
        `init`: String? = nil,
        name: String? = nil,
        author: String? = nil,
        intro: String? = nil,
        kind: String? = nil,
        lastChapter: String? = nil,
        updateTime: String? = nil,
        coverUrl: String? = nil,
        tocUrl: String? = nil,
        wordCount: String? = nil,
        canReName: String? = nil
    ) {
        self.`init` = `init`
        self.name = name
        self.author = author
        self.intro = intro
        self.kind = kind
        self.lastChapter = lastChapter
        self.updateTime = updateTime
        self.coverUrl = coverUrl
        self.tocUrl = tocUrl
        self.wordCount = wordCount
        self.canReName = canReName
    }
}

public struct TocRule: Codable, Hashable, Sendable {
    public var preUpdateJs: String?
    public var chapterList: String?
    public var chapterName: String?
    public var chapterUrl: String?
    public var formatJs: String?
    public var isVolume: String?
    public var isVip: String?
    public var isPay: String?
    public var updateTime: String?
    public var nextTocUrl: String?

    public init(
        preUpdateJs: String? = nil,
        chapterList: String? = nil,
        chapterName: String? = nil,
        chapterUrl: String? = nil,
        formatJs: String? = nil,
        isVolume: String? = nil,
        isVip: String? = nil,
        isPay: String? = nil,
        updateTime: String? = nil,
        nextTocUrl: String? = nil
    ) {
        self.preUpdateJs = preUpdateJs
        self.chapterList = chapterList
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
        self.formatJs = formatJs
        self.isVolume = isVolume
        self.isVip = isVip
        self.isPay = isPay
        self.updateTime = updateTime
        self.nextTocUrl = nextTocUrl
    }
}

public struct ContentRule: Codable, Hashable, Sendable {
    public var content: String?
    public var title: String?
    public var nextContentUrl: String?
    public var webJs: String?
    public var sourceRegex: String?
    public var replaceRegex: String?
    public var imageStyle: String?
    public var payAction: String?

    public init(
        content: String? = nil,
        title: String? = nil,
        nextContentUrl: String? = nil,
        webJs: String? = nil,
        sourceRegex: String? = nil,
        replaceRegex: String? = nil,
        imageStyle: String? = nil,
        payAction: String? = nil
    ) {
        self.content = content
        self.title = title
        self.nextContentUrl = nextContentUrl
        self.webJs = webJs
        self.sourceRegex = sourceRegex
        self.replaceRegex = replaceRegex
        self.imageStyle = imageStyle
        self.payAction = payAction
    }
}

// MARK: - Flexible Decoding Helpers

private extension KeyedDecodingContainer {
    func decodeFlexibleInt(forKey key: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b ? 1 : 0 }
        return nil
    }

    func decodeFlexibleInt64(forKey key: Key) -> Int64? {
        if let v = try? decodeIfPresent(Int64.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return Int64(v) }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int64(s) }
        return nil
    }

    func decodeFlexibleBool(forKey key: Key) -> Bool? {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i != 0 }
        if let s = try? decodeIfPresent(String.self, forKey: key) {
            return ["true", "1", "yes"].contains(s.lowercased())
        }
        return nil
    }
}
