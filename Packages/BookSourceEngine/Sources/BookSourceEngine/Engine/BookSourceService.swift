import Foundation

/// High-level service coordinating HTTP fetching and rule evaluation for search, detail, TOC, content, and source debugging.
public final class BookSourceService: @unchecked Sendable {
    public static let shared = BookSourceService()

    private let httpClient: SourceHTTPClient

    public init(httpClient: SourceHTTPClient = .shared) {
        self.httpClient = httpClient
    }

    // MARK: - Search

    public func search(
        keyword: String,
        page: Int = 1,
        source: BookSource,
        timeout: TimeInterval = 6.5
    ) async throws -> [SearchBookResult] {
        guard let searchUrl = source.searchUrl, !searchUrl.isEmpty else {
            throw BookSourceError.missingRule("searchUrl")
        }
        guard let rule = source.ruleSearch else {
            throw BookSourceError.missingRule("ruleSearch")
        }

        let response = try await httpClient.fetch(
            urlRule: searchUrl,
            baseUrl: source.bookSourceUrl,
            headers: source.parsedHeaders,
            keyword: keyword,
            page: page,
            timeout: timeout
        )

        let results = parseSearchResults(html: response.body, baseUrl: response.finalURL, source: source, rule: rule)
        if !results.isEmpty {
            return results
        }

        // Fallback: some novel sites redirect exact-match search directly to the book detail page.
        if response.finalURL != response.requestURL, source.ruleBookInfo != nil {
            let detail = parseBookDetail(
                html: response.body,
                baseUrl: response.finalURL,
                bookUrl: response.finalURL,
                source: source
            )
            if !detail.name.isEmpty {
                return [
                    SearchBookResult(
                        name: detail.name,
                        author: detail.author,
                        intro: detail.intro,
                        kind: detail.kind,
                        lastChapter: detail.lastChapter,
                        updateTime: detail.updateTime,
                        bookUrl: detail.bookUrl,
                        coverUrl: detail.coverUrl,
                        wordCount: detail.wordCount,
                        sourceUrl: source.bookSourceUrl,
                        sourceName: source.bookSourceName,
                        sourceType: source.bookSourceType
                    )
                ]
            }
        }
        return []
    }

    /// Parses search results directly from HTML/JSON (also exposed for unit testing & debugger).
    public func parseSearchResults(
        html: String,
        baseUrl: String,
        source: BookSource,
        rule: SearchRule
    ) -> [SearchBookResult] {
        let rootAnalyzer = RuleAnalyzer(content: html, baseUrl: baseUrl)
        let items = rootAnalyzer.getElements(rule.bookList)

        var results: [SearchBookResult] = []
        for item in items {
            let analyzer = RuleAnalyzer(context: item, baseUrl: baseUrl)
            let name = analyzer.getString(rule.name)
            guard !name.isEmpty else { continue }
            let bookUrl = analyzer.getString(rule.bookUrl, isUrl: true)
            guard !bookUrl.isEmpty else { continue }

            let author = TextSanitizer.clean(analyzer.getString(rule.author))
            let intro = TextSanitizer.clean(analyzer.getString(rule.intro))
            let kind = analyzer.getString(rule.kind)
            let lastChapter = analyzer.getString(rule.lastChapter)
            let updateTime = analyzer.getString(rule.updateTime)
            let coverUrl = analyzer.getString(rule.coverUrl, isUrl: true)
            let wordCount = analyzer.getString(rule.wordCount)

            results.append(SearchBookResult(
                name: name,
                author: author.isEmpty ? "未知作者" : author,
                intro: intro.isEmpty ? nil : intro,
                kind: kind.isEmpty ? nil : kind,
                lastChapter: lastChapter.isEmpty ? nil : lastChapter,
                updateTime: updateTime.isEmpty ? nil : updateTime,
                bookUrl: bookUrl,
                coverUrl: coverUrl.isEmpty ? nil : coverUrl,
                wordCount: wordCount.isEmpty ? nil : wordCount,
                sourceUrl: source.bookSourceUrl,
                sourceName: source.bookSourceName,
                sourceType: source.bookSourceType
            ))
        }
        return results
    }

    // MARK: - Book Detail

    public func fetchBookDetail(bookUrl: String, source: BookSource, fallbackName: String = "", fallbackAuthor: String = "") async throws -> BookDetail {
        let response = try await httpClient.fetch(
            urlRule: bookUrl,
            baseUrl: source.bookSourceUrl,
            headers: source.parsedHeaders
        )
        return parseBookDetail(
            html: response.body,
            baseUrl: response.finalURL,
            bookUrl: bookUrl,
            source: source,
            fallbackName: fallbackName,
            fallbackAuthor: fallbackAuthor
        )
    }

    public func parseBookDetail(
        html: String,
        baseUrl: String,
        bookUrl: String,
        source: BookSource,
        fallbackName: String = "",
        fallbackAuthor: String = ""
    ) -> BookDetail {
        let analyzer = RuleAnalyzer(content: html, baseUrl: baseUrl)
        let rule = source.ruleBookInfo

        let name = TextSanitizer.clean(analyzer.getString(rule?.name))
        let author = TextSanitizer.clean(analyzer.getString(rule?.author))
        let intro = TextSanitizer.clean(analyzer.getString(rule?.intro))
        let kind = analyzer.getString(rule?.kind)
        let lastChapter = analyzer.getString(rule?.lastChapter)
        let updateTime = analyzer.getString(rule?.updateTime)
        let coverUrl = analyzer.getString(rule?.coverUrl, isUrl: true)
        let tocUrl = analyzer.getString(rule?.tocUrl, isUrl: true)
        let wordCount = analyzer.getString(rule?.wordCount)

        return BookDetail(
            name: name.isEmpty ? fallbackName : name,
            author: author.isEmpty ? (fallbackAuthor.isEmpty ? "未知作者" : fallbackAuthor) : author,
            intro: intro.isEmpty ? nil : intro,
            kind: kind.isEmpty ? nil : kind,
            lastChapter: lastChapter.isEmpty ? nil : lastChapter,
            updateTime: updateTime.isEmpty ? nil : updateTime,
            coverUrl: coverUrl.isEmpty ? nil : coverUrl,
            tocUrl: tocUrl.isEmpty ? bookUrl : tocUrl,
            wordCount: wordCount.isEmpty ? nil : wordCount,
            bookUrl: bookUrl,
            sourceUrl: source.bookSourceUrl,
            sourceName: source.bookSourceName
        )
    }

    // MARK: - Chapter List (TOC)

    public func fetchChapterList(tocUrl: String, source: BookSource) async throws -> [ChapterInfo] {
        guard let rule = source.ruleToc else {
            throw BookSourceError.missingRule("ruleToc")
        }
        let response = try await httpClient.fetch(
            urlRule: tocUrl,
            baseUrl: source.bookSourceUrl,
            headers: source.parsedHeaders
        )
        return parseChapterList(html: response.body, baseUrl: response.finalURL, rule: rule)
    }

    public func parseChapterList(html: String, baseUrl: String, rule: TocRule) -> [ChapterInfo] {
        let rootAnalyzer = RuleAnalyzer(content: html, baseUrl: baseUrl)
        let items = rootAnalyzer.getElements(rule.chapterList)

        var rawChapters: [(title: String, url: String)] = []
        for item in items {
            let analyzer = RuleAnalyzer(context: item, baseUrl: baseUrl)
            let title = TextSanitizer.clean(analyzer.getString(rule.chapterName))
            let url = analyzer.getString(rule.chapterUrl, isUrl: true)
            guard !title.isEmpty else { continue }
            rawChapters.append((title: title, url: url.isEmpty ? baseUrl : url))
        }

        let cleaned = Self.normalizeChapterOrder(rawChapters)
        return cleaned.enumerated().map { idx, ch in
            ChapterInfo(index: idx, title: ch.title, url: ch.url)
        }
    }

    /// Cleans messy novel TOCs:
    /// 1. Deduplicates repeated URLs (keeping the LAST occurrence so "最新章节" header duplicates are dropped).
    /// 2. Strips leading descending "最新章节" prefix if followed by Chapter 1..N.
    /// 3. Reverses fully descending chapter lists into ascending order.
    public static func normalizeChapterOrder(_ chapters: [(title: String, url: String)]) -> [(title: String, url: String)] {
        guard chapters.count > 1 else { return chapters }

        // 1. Deduplicate by URL, keeping the LAST occurrence (main TOC comes after "最新章节")
        var lastIndexByURL: [String: Int] = [:]
        for (idx, ch) in chapters.enumerated() {
            if !ch.url.isEmpty {
                lastIndexByURL[ch.url] = idx
            }
        }
        var deduped: [(title: String, url: String)] = []
        deduped.reserveCapacity(chapters.count)
        for (idx, ch) in chapters.enumerated() {
            if ch.url.isEmpty || lastIndexByURL[ch.url] == idx {
                deduped.append(ch)
            }
        }

        // 2. Strip leading descending "最新章节" block (e.g. 516, 515, ..., 505, 1, 2, 3...)
        let numbers = deduped.map { extractChapterNumber(from: $0.title) }
        if deduped.count >= 4 {
            let scanLimit = min(25, deduped.count - 2)
            var dropCount = 0
            for i in 1..<scanLimit {
                if let prev = numbers[i - 1], let curr = numbers[i],
                   prev > 20, curr <= 5,
                   let next = numbers[i + 1], next > curr {
                    dropCount = i
                    break
                }
            }
            if dropCount > 0 {
                deduped.removeFirst(dropCount)
            }
        }

        // 3. Detect fully reversed TOC (descending chapter numbers across the list)
        let finalNums = deduped.compactMap { extractChapterNumber(from: $0.title) }
        if finalNums.count >= 4 {
            var ascendingPairs = 0
            var descendingPairs = 0
            for i in 1..<finalNums.count {
                if finalNums[i] > finalNums[i - 1] { ascendingPairs += 1 }
                else if finalNums[i] < finalNums[i - 1] { descendingPairs += 1 }
            }
            if descendingPairs > ascendingPairs * 2,
               let firstNum = finalNums.first,
               let lastNum = finalNums.last,
               firstNum > lastNum {
                deduped.reverse()
            }
        }

        return deduped
    }

    private static func extractChapterNumber(from title: String) -> Int? {
        // Match Arabic digits: 第123章 / 123. / Chapter 123
        if let regex = try? NSRegularExpression(pattern: "(?:第\\s*([0-9]+)\\s*[章节回卷话]|^\\s*([0-9]+)[\\.、\\s]|Chapter\\s+([0-9]+))", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..<title.endIndex, in: title)) {
            for g in 1..<match.numberOfRanges {
                let r = match.range(at: g)
                if r.location != NSNotFound, let swiftRange = Range(r, in: title), let n = Int(title[swiftRange]) {
                    return n
                }
            }
        }
        // Match Chinese numerals: 第一百二十三章
        if let regex = try? NSRegularExpression(pattern: "第\\s*([零一二三四五六七八九十百千万两]+)\\s*[章节回卷话]"),
           let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..<title.endIndex, in: title)),
           match.numberOfRanges > 1,
           let swiftRange = Range(match.range(at: 1), in: title) {
            return parseChineseNumber(String(title[swiftRange]))
        }
        return nil
    }

    private static func parseChineseNumber(_ text: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        let units: [Character: Int] = ["十": 10, "百": 100, "千": 1000, "万": 10000]
        var total = 0
        var current = 0
        var hasValid = false

        for ch in text {
            if let d = digits[ch] {
                current = d
                hasValid = true
            } else if let u = units[ch] {
                hasValid = true
                if u == 10000 {
                    total = (total + current) * u
                    current = 0
                } else {
                    total += (current == 0 ? 1 : current) * u
                    current = 0
                }
            }
        }
        total += current
        return hasValid ? total : nil
    }

    // MARK: - Chapter Content

    public func fetchChapterContent(chapterUrl: String, title: String, source: BookSource) async throws -> ChapterContent {
        guard let rule = source.ruleContent else {
            throw BookSourceError.missingRule("ruleContent")
        }
        let isImageSource = source.bookSourceType == 2
        var currentUrl = chapterUrl
        var visited = Set<String>()
        var combinedPages: [String] = []
        let maxPages = 8

        while !currentUrl.isEmpty && !visited.contains(currentUrl) && combinedPages.count < maxPages {
            visited.insert(currentUrl)
            let response = try await httpClient.fetch(
                urlRule: currentUrl,
                baseUrl: source.bookSourceUrl,
                headers: source.parsedHeaders
            )
            let parsed = parseChapterContent(
                html: response.body,
                baseUrl: response.finalURL,
                title: title,
                rule: rule,
                isImageSource: isImageSource
            )
            if !parsed.body.isEmpty {
                combinedPages.append(parsed.body)
            }
            let analyzer = RuleAnalyzer(content: response.body, baseUrl: response.finalURL)
            if let nextRule = rule.nextContentUrl, !nextRule.isEmpty {
                let nextUrl = analyzer.getString(nextRule, isUrl: true)
                if !nextUrl.isEmpty && nextUrl != currentUrl && !visited.contains(nextUrl) {
                    currentUrl = nextUrl
                } else {
                    break
                }
            } else {
                break
            }
        }

        let body = combinedPages.joined(separator: "\n")
        return ChapterContent(title: title, body: body, chapterUrl: chapterUrl)
    }

    public func parseChapterContent(
        html: String,
        baseUrl: String,
        title: String,
        rule: ContentRule,
        isImageSource: Bool = false
    ) -> ChapterContent {
        let analyzer = RuleAnalyzer(content: html, baseUrl: baseUrl)
        let raw = analyzer.getString(rule.content)

        // Extract image URLs for comic/image sources or chapters whose rule returns `<img>` tags
        if isImageSource || raw.range(of: "<img", options: .caseInsensitive) != nil {
            var images = ChapterContent.extractImageUrls(
                from: raw,
                baseUrl: baseUrl,
                allowAnyHTTPURL: isImageSource
            )
            // Fallback for container rules like `//div[@class='comic']` where `getString` strips `<img>` tags
            if images.isEmpty && isImageSource {
                let elements = analyzer.getElements(rule.content)
                let combinedHTML = elements.map(\.rawString).joined(separator: "\n")
                images = ChapterContent.extractImageUrls(
                    from: combinedHTML,
                    baseUrl: baseUrl,
                    allowAnyHTTPURL: true
                )
            }
            if !images.isEmpty {
                let serialized = images.map { "<img src=\"\($0)\"/>" }.joined(separator: "\n")
                return ChapterContent(title: title, body: serialized, chapterUrl: baseUrl)
            }
        }

        return ChapterContent(title: title, body: cleanChapterBody(raw), chapterUrl: baseUrl)
    }

    private func cleanChapterBody(_ raw: String) -> String {
        TextSanitizer.clean(raw)
    }

    // MARK: - Live Source Debugger

    public func debugSource(
        _ source: BookSource,
        keyword: String,
        onLog: @Sendable @escaping (SourceDebugLog) -> Void
    ) async {
        onLog(SourceDebugLog(stage: "搜索", level: .info, message: "开始调试书源「\(source.bookSourceName)」，关键词：\(keyword)"))

        do {
            let results = try await search(keyword: keyword, source: source)
            guard let first = results.first else {
                onLog(SourceDebugLog(stage: "搜索", level: .warning, message: "搜索返回 0 条结果，请检查 searchUrl 或 ruleSearch.bookList"))
                return
            }
            onLog(SourceDebugLog(stage: "搜索", level: .success, message: "解析到 \(results.count) 本书，首条：《\(first.name)》- \(first.author)"))

            onLog(SourceDebugLog(stage: "详情", level: .info, message: "请求详情页：\(first.bookUrl)"))
            let detail = try await fetchBookDetail(bookUrl: first.bookUrl, source: source, fallbackName: first.name, fallbackAuthor: first.author)
            onLog(SourceDebugLog(stage: "详情", level: .success, message: "书名：\(detail.name)，目录地址：\(detail.tocUrl)"))

            onLog(SourceDebugLog(stage: "目录", level: .info, message: "拉取目录列表..."))
            let chapters = try await fetchChapterList(tocUrl: detail.tocUrl, source: source)
            guard let firstChapter = chapters.first else {
                onLog(SourceDebugLog(stage: "目录", level: .warning, message: "目录解析为 0 章，请检查 ruleToc.chapterList"))
                return
            }
            onLog(SourceDebugLog(stage: "目录", level: .success, message: "共解析 \(chapters.count) 章，首章：\(firstChapter.title)"))

            onLog(SourceDebugLog(stage: "正文", level: .info, message: "拉取首章正文：\(firstChapter.url)"))
            let content = try await fetchChapterContent(chapterUrl: firstChapter.url, title: firstChapter.title, source: source)
            let preview = String(content.body.prefix(120)).replacingOccurrences(of: "\n", with: " ")
            if content.body.isEmpty {
                onLog(SourceDebugLog(stage: "正文", level: .warning, message: "正文为空，请检查 ruleContent.content"))
            } else {
                onLog(SourceDebugLog(stage: "正文", level: .success, message: "正文共 \(content.body.count) 字，预览：\(preview)..."))
            }
        } catch {
            onLog(SourceDebugLog(stage: "异常", level: .error, message: error.localizedDescription))
        }
    }
}
