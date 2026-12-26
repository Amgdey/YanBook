import Foundation
import UIKit

/// Automatically scrapes high-resolution book covers from Douban
/// and caches them locally (with proper Referer headers to bypass hotlink blocks).
actor DoubanCoverScraper {
    static let shared = DoubanCoverScraper()

    private let session: URLSession
    private var inFlightBookIds: Set<String> = []

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    /// Fetches a Douban cover image for the given book and returns raw image Data if found.
    func fetchCoverData(bookId: String, title: String, author: String) async -> Data? {
        guard !inFlightBookIds.contains(bookId) else { return nil }
        inFlightBookIds.insert(bookId)
        defer { inFlightBookIds.remove(bookId) }

        let queries = buildCandidateQueries(title: title)
        guard !queries.isEmpty else { return nil }

        var imageUrl: String?

        // Try each cleaned candidate query against Douban endpoints, then WeRead fallback
        for query in queries {
            if let found = await querySubjectSuggest(title: query, author: author) {
                imageUrl = found
                break
            }
            if let found = await queryMobileRexxar(title: query, author: author) {
                imageUrl = found
                break
            }
            if let found = await queryWeRead(title: query, author: author) {
                imageUrl = found
                break
            }
        }

        guard let rawUrl = imageUrl, !rawUrl.isEmpty else { return nil }

        // Upgrade small thumbnail URLs to high-resolution variants
        let highResUrl = rawUrl
            .replacingOccurrences(of: "/view/subject/s/public/", with: "/view/subject/l/public/")
            .replacingOccurrences(of: "/view/subject/m/public/", with: "/view/subject/l/public/")
            .replacingOccurrences(of: "/s_", with: "/t6_")
            .replacingOccurrences(of: "http://", with: "https://")

        if let data = await downloadImage(urlString: highResUrl) {
            return data
        }
        if highResUrl != rawUrl {
            return await downloadImage(urlString: rawUrl.replacingOccurrences(of: "http://", with: "https://"))
        }
        return nil
    }

    // MARK: - Smart Title Normalization

    private static let bracketRegex = try? NSRegularExpression(
        pattern: "[（(\\[【][^）)\\]】]*[）)\\]】]",
        options: []
    )
    private static let suffixNoiseRegex = try? NSRegularExpression(
        pattern: "(?i)(?:\\.(?:txt|epub|mobi|azw3|pdf)|(?:精校|完结|全本|全集|珍藏|插图|无删减|校对|修订|典藏|新版|第[一二三四五六七八九十0-9]+[部卷册季])+版?)$",
        options: []
    )

    private func buildCandidateQueries(title: String) -> [String] {
        let basic = title
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !basic.isEmpty else { return [] }

        var results: [String] = []
        func appendUnique(_ s: String) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 1 && !results.contains(trimmed) {
                results.append(trimmed)
            }
        }

        // 1. Strip parenthesized/bracketed metadata like "(刘慈欣) (Z-Library)" or "（全集）"
        var stripped = basic
        if let br = Self.bracketRegex {
            stripped = br.stringByReplacingMatches(
                in: stripped,
                range: NSRange(stripped.startIndex..<stripped.endIndex, in: stripped),
                withTemplate: ""
            )
        }
        if let sr = Self.suffixNoiseRegex {
            stripped = sr.stringByReplacingMatches(
                in: stripped,
                range: NSRange(stripped.startIndex..<stripped.endIndex, in: stripped),
                withTemplate: ""
            )
        }
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        appendUnique(stripped)

        // 2. Main title before subtitle separators (e.g. "人类简史：从动物到上帝" -> "人类简史")
        for sep in ["：", ":", "——", "—", " - ", "_"] {
            if let range = stripped.range(of: sep) {
                let prefix = String(stripped[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if prefix.count >= 2 {
                    appendUnique(prefix)
                }
            }
        }

        // 3. Fallback to original title
        appendUnique(basic)
        return results
    }

    // MARK: - Douban Search Endpoints

    private func querySubjectSuggest(title: String, author: String) async -> String? {
        guard let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://book.douban.com/j/subject_suggest?q=\(encoded)") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://book.douban.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }

        let books = list.filter { ($0["type"] as? String) == "b" || ($0["pic"] as? String)?.isEmpty == false }
        guard !books.isEmpty else { return nil }

        let normTitle = title.lowercased()
        let normAuthor = author.lowercased()

        let best = books.max { lhs, rhs in
            score(item: lhs, title: normTitle, author: normAuthor) < score(item: rhs, title: normTitle, author: normAuthor)
        }

        guard let pic = best?["pic"] as? String, !pic.isEmpty, !pic.contains("book-default") else {
            return nil
        }
        return pic
    }

    private func queryMobileRexxar(title: String, author: String) async -> String? {
        guard let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://m.douban.com/rexxar/api/v2/search?q=\(encoded)&type=book") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://m.douban.com/search/?query=\(encoded)&type=book", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        // Douban Rexxar returns `subjects: { items: [...] }` (a dictionary, not a direct array)
        let rawItems: [[String: Any]] =
            ((root["subjects"] as? [String: Any])?["items"] as? [[String: Any]])
            ?? (root["subjects"] as? [[String: Any]])
            ?? ((root["books"] as? [String: Any])?["items"] as? [[String: Any]])
            ?? []

        guard !rawItems.isEmpty else { return nil }

        // Strongly prefer `target_type == "book"` over movie/tv results
        let bookItems = rawItems.filter { ($0["target_type"] as? String) == "book" }
        let candidates = bookItems.isEmpty ? rawItems : bookItems

        let normTitle = title.lowercased()
        let normAuthor = author.lowercased()

        let scored: [(cover: String, score: Int)] = candidates.compactMap { item in
            let target = (item["target"] as? [String: Any]) ?? item
            let cover = (target["cover_url"] as? String)
                ?? ((target["pic"] as? [String: Any])?["large"] as? String)
                ?? ((target["pic"] as? [String: Any])?["normal"] as? String)
            guard let cover, !cover.isEmpty, !cover.contains("book-default") else { return nil }

            let itemTitle = (target["title"] as? String ?? "").lowercased()
            let subtitle = (target["card_subtitle"] as? String ?? "").lowercased()
            var s = 0
            if (item["target_type"] as? String) == "book" { s += 30 }
            if itemTitle == normTitle { s += 50 }
            else if itemTitle.contains(normTitle) || normTitle.contains(itemTitle) { s += 25 }
            if !normAuthor.isEmpty && normAuthor != "未知作者" && normAuthor != "本地导入" && subtitle.contains(normAuthor) {
                s += 40
            }
            return (cover, s)
        }

        return scored.max(by: { $0.score < $1.score })?.cover
    }

    private func queryWeRead(title: String, author: String) async -> String? {
        guard let encoded = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://weread.qq.com/web/search/global?keyword=\(encoded)&maxIdx=0&fragmentSize=120&count=6") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let books = root["books"] as? [[String: Any]],
              !books.isEmpty else {
            return nil
        }

        let normTitle = title.lowercased()
        let normAuthor = author.lowercased()

        let scored: [(cover: String, score: Int)] = books.compactMap { entry in
            guard let info = entry["bookInfo"] as? [String: Any],
                  let cover = info["cover"] as? String,
                  !cover.isEmpty else { return nil }
            let itemTitle = (info["title"] as? String ?? "").lowercased()
            let itemAuthor = (info["author"] as? String ?? "").lowercased()
            var s = 0
            if itemTitle == normTitle { s += 60 }
            else if itemTitle.contains(normTitle) || normTitle.contains(itemTitle) { s += 30 }
            if !normAuthor.isEmpty && normAuthor != "未知作者" && normAuthor != "本地导入"
                && (itemAuthor.contains(normAuthor) || normAuthor.contains(itemAuthor)) {
                s += 40
            }
            return (cover, s)
        }

        return scored.max(by: { $0.score < $1.score })?.cover
    }

    private func score(item: [String: Any], title: String, author: String) -> Int {
        let itemTitle = (item["title"] as? String ?? "").lowercased()
        let itemAuthor = (item["author_name"] as? String ?? "").lowercased()
        var s = 0
        if itemTitle == title { s += 50 }
        else if itemTitle.contains(title) || title.contains(itemTitle) { s += 25 }
        if !author.isEmpty && author != "未知作者" && author != "本地导入"
            && (itemAuthor.contains(author) || author.contains(itemAuthor)) {
            s += 40
        }
        if let pic = item["pic"] as? String, !pic.isEmpty, !pic.contains("book-default") {
            s += 10
        }
        return s
    }

    // MARK: - Image Download (with Douban Referer)

    private func downloadImage(urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        if url.host?.contains("douban") == true {
            request.setValue("https://book.douban.com/", forHTTPHeaderField: "Referer")
        }

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count > 1024,
              UIImage(data: data) != nil else {
            return nil
        }
        return data
    }
}
