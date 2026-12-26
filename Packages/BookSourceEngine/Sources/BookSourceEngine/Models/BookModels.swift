import Foundation

public struct SearchBookResult: Codable, Identifiable, Hashable, Sendable {
    public var id: String { "\(sourceUrl)::\(bookUrl)" }

    public var name: String
    public var author: String
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var bookUrl: String
    public var coverUrl: String?
    public var wordCount: String?
    public var sourceUrl: String
    public var sourceName: String
    public var sourceType: Int

    public init(
        name: String,
        author: String,
        intro: String? = nil,
        kind: String? = nil,
        lastChapter: String? = nil,
        updateTime: String? = nil,
        bookUrl: String,
        coverUrl: String? = nil,
        wordCount: String? = nil,
        sourceUrl: String,
        sourceName: String,
        sourceType: Int = 0
    ) {
        self.name = name
        self.author = author
        self.intro = intro
        self.kind = kind
        self.lastChapter = lastChapter
        self.updateTime = updateTime
        self.bookUrl = bookUrl
        self.coverUrl = coverUrl
        self.wordCount = wordCount
        self.sourceUrl = sourceUrl
        self.sourceName = sourceName
        self.sourceType = sourceType
    }
}

public struct BookDetail: Codable, Hashable, Sendable {
    public var name: String
    public var author: String
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var updateTime: String?
    public var coverUrl: String?
    public var tocUrl: String
    public var wordCount: String?
    public var bookUrl: String
    public var sourceUrl: String
    public var sourceName: String

    public init(
        name: String,
        author: String,
        intro: String? = nil,
        kind: String? = nil,
        lastChapter: String? = nil,
        updateTime: String? = nil,
        coverUrl: String? = nil,
        tocUrl: String,
        wordCount: String? = nil,
        bookUrl: String,
        sourceUrl: String,
        sourceName: String
    ) {
        self.name = name
        self.author = author
        self.intro = intro
        self.kind = kind
        self.lastChapter = lastChapter
        self.updateTime = updateTime
        self.coverUrl = coverUrl
        self.tocUrl = tocUrl
        self.wordCount = wordCount
        self.bookUrl = bookUrl
        self.sourceUrl = sourceUrl
        self.sourceName = sourceName
    }
}

public struct ChapterInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: String { "\(index)::\(url)" }

    public var index: Int
    public var title: String
    public var url: String
    public var isVolume: Bool
    public var isVip: Bool

    public init(
        index: Int,
        title: String,
        url: String,
        isVolume: Bool = false,
        isVip: Bool = false
    ) {
        self.index = index
        self.title = title
        self.url = url
        self.isVolume = isVolume
        self.isVip = isVip
    }
}

public struct ChapterContent: Codable, Hashable, Sendable {
    public var title: String
    public var body: String
    public var chapterUrl: String

    public init(title: String, body: String, chapterUrl: String) {
        self.title = title
        self.body = body
        self.chapterUrl = chapterUrl
    }

    /// Returns extracted image URLs if this chapter is a comic/image chapter (stored as `<img src="..."/>` or image URL lines).
    public var imageUrls: [String] {
        Self.extractImageUrls(from: body, baseUrl: chapterUrl, allowAnyHTTPURL: false)
    }

    public var isImageChapter: Bool {
        !imageUrls.isEmpty
    }

    /// Extracts image URLs from `<img ...>` tags (supporting `data-original`/`data-src`/`data-lazy-src`/`src`)
    /// and/or plain URL lines (optionally accepting any http/https URL when `allowAnyHTTPURL` is true for comic sources).
    public static func extractImageUrls(
        from raw: String,
        baseUrl: String? = nil,
        allowAnyHTTPURL: Bool = false
    ) -> [String] {
        guard !raw.isEmpty else { return [] }
        var results: [String] = []
        var seen = Set<String>()

        func appendResolved(_ candidate: String) {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.hasPrefix("data:image/svg"),
                  !trimmed.hasPrefix("javascript:") else { return }

            // Preserve optional Legado `,{"headers":{...}}` suffix while resolving base URL
            let resolved: String
            if let commaBrace = trimmed.range(of: ",{"), trimmed.hasSuffix("}") {
                let urlPart = String(trimmed[..<commaBrace.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let optPart = String(trimmed[commaBrace.lowerBound...])
                let abs = baseUrl.map { RuleAnalyzer.resolveURL(urlPart, baseUrl: $0) } ?? urlPart
                resolved = abs + optPart
            } else if let baseUrl, !baseUrl.isEmpty {
                resolved = RuleAnalyzer.resolveURL(trimmed, baseUrl: baseUrl)
            } else {
                resolved = trimmed.hasPrefix("//") ? ("https:" + trimmed) : trimmed
            }

            guard !resolved.isEmpty, !seen.contains(resolved) else { return }
            seen.insert(resolved)
            results.append(resolved)
        }

        // 1. Parse `<img ...>` tags in HTML
        if raw.range(of: "<img", options: .caseInsensitive) != nil,
           let imgTagRegex = try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive]) {
            let nsRaw = raw as NSString
            let matches = imgTagRegex.matches(in: raw, range: NSRange(location: 0, length: nsRaw.length))
            let attrNames = ["data-original", "data-src", "data-lazy-src", "data-url", "data-echo", "src"]
            for m in matches {
                let tag = nsRaw.substring(with: m.range)
                for attr in attrNames {
                    if let val = extractHTMLAttribute(attr, from: tag), !val.isEmpty {
                        appendResolved(val)
                        break
                    }
                }
            }
        }

        // 2. Parse plain URL lines (e.g. from `//img/@src`, `//img/@data-src`, JSONPath, or `@js:`)
        let imageExtPattern = #"(?i)\.(jpg|jpeg|png|webp|gif|bmp|avif)(\?.*)?$"#
        let lines = raw.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("<") else { continue }
            let urlCandidate = line.components(separatedBy: ",{").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? line
            let isHTTP = urlCandidate.hasPrefix("http://") || urlCandidate.hasPrefix("https://") || urlCandidate.hasPrefix("//")
            let hasImageExt = urlCandidate.range(of: imageExtPattern, options: .regularExpression) != nil
            if (allowAnyHTTPURL && (isHTTP || (urlCandidate.hasPrefix("/") && hasImageExt))) || (isHTTP && hasImageExt) {
                appendResolved(line)
            }
        }

        return results
    }

    private static func extractHTMLAttribute(_ name: String, from tag: String) -> String? {
        let pattern = #"(?i)\b\#(name)\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..<tag.endIndex, in: tag)) else {
            return nil
        }
        for idx in 1..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound, let swiftRange = Range(r, in: tag) {
                let val = String(tag[swiftRange])
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty { return val }
            }
        }
        return nil
    }
}

public struct SourceImportReport: Sendable {
    public enum DetectedFormat: String, Sendable {
        case legadoJSON = "Legado 3.0 JSON"
        case xiangseJSON = "香色闺阁 JSON"
        case xiangseXBS = "香色闺阁 .xbs"
        case mixed = "混合格式"
    }

    public var format: DetectedFormat
    public var sources: [BookSource]
    public var warnings: [String]

    public init(format: DetectedFormat, sources: [BookSource], warnings: [String] = []) {
        self.format = format
        self.sources = sources
        self.warnings = warnings
    }
}

public struct SourceDebugLog: Identifiable, Sendable {
    public enum Level: String, Sendable {
        case info = "INFO"
        case success = "OK"
        case warning = "WARN"
        case error = "ERR"
    }

    public let id = UUID()
    public let timestamp: Date
    public let stage: String
    public let level: Level
    public let message: String

    public init(stage: String, level: Level, message: String, timestamp: Date = Date()) {
        self.stage = stage
        self.level = level
        self.message = message
        self.timestamp = timestamp
    }
}

public enum BookSourceError: LocalizedError, Sendable {
    case invalidURL(String)
    case missingRule(String)
    case networkFailure(String)
    case parseFailure(String)
    case unsupportedFormat(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "无效的链接: \(url)"
        case .missingRule(let name): return "书源缺少必要规则: \(name)"
        case .networkFailure(let detail): return "网络请求失败: \(detail)"
        case .parseFailure(let detail): return "解析失败: \(detail)"
        case .unsupportedFormat(let detail): return "不支持的书源格式: \(detail)"
        }
    }
}
