import Foundation
import Compression

/// Unified book source importer supporting:
/// - Legado 3.0 JSON (single object or array)
/// - 香色闺阁 (Xiangse Guige) JSON (object, array, or URL-keyed dictionary)
/// - 香色闺阁 `.xbs` files (plain JSON, zlib/gzip compressed, or binary-wrapped JSON)
public enum SourceImporter {

    public static func importData(_ data: Data) throws -> SourceImportReport {
        // 1. Try direct UTF-8 JSON
        if let report = tryParseJSONData(data, fromXBS: false) {
            return report
        }

        // 2. Try香色闺阁 XXTEA encrypted .xbs binary format
        if let decrypted = decryptXiangseXBS(data),
           let report = tryParseJSONData(decrypted, fromXBS: true) {
            return report
        }

        // 3. Try zlib / gzip decompression (common in custom .xbs exports)
        if let decompressed = decompressIfPossible(data),
           let report = tryParseJSONData(decompressed, fromXBS: true) {
            return report
        }

        // 4. Try scanning for embedded JSON object/array inside binary .xbs container
        if let extracted = extractEmbeddedJSON(from: data),
           let report = tryParseJSONData(extracted, fromXBS: true) {
            return report
        }

        // 5. Try Property List (some iOS .xbs exports wrap dictionary in binary plist)
        if let plistObj = try? PropertyListSerialization.propertyList(from: data, format: nil),
           JSONSerialization.isValidJSONObject(plistObj),
           let jsonData = try? JSONSerialization.data(withJSONObject: plistObj),
           let report = tryParseJSONData(jsonData, fromXBS: true) {
            return report
        }

        throw BookSourceError.unsupportedFormat("未能识别为 Legado 3.0 JSON 或香色闺阁 (.xbs / JSON) 书源格式")
    }

    public static func importText(_ text: String) throws -> SourceImportReport {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw BookSourceError.unsupportedFormat("文本编码无效")
        }
        return try importData(data)
    }

    // MARK: - JSON Format Detection & Conversion

    private static func tryParseJSONData(_ data: Data, fromXBS: Bool) -> SourceImportReport? {
        guard let jsonObj = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        // Case A: Array of sources
        if let array = jsonObj as? [[String: Any]] {
            var legadoCount = 0
            var xiangseCount = 0
            var results: [BookSource] = []
            var warnings: [String] = []

            for (idx, dict) in array.enumerated() {
                if isLegadoDict(dict) {
                    if let source = decodeLegado(dict) {
                        results.append(source)
                        legadoCount += 1
                    } else {
                        warnings.append("第 \(idx + 1) 条 Legado 书源解码失败")
                    }
                } else if isXiangseDict(dict) {
                    if let source = convertXiangseDict(dict, fallbackUrl: nil) {
                        results.append(source)
                        xiangseCount += 1
                    } else {
                        warnings.append("第 \(idx + 1) 条香色闺阁书源转换失败")
                    }
                }
            }

            guard !results.isEmpty else { return nil }
            let format: SourceImportReport.DetectedFormat
            if fromXBS {
                format = .xiangseXBS
            } else if legadoCount > 0 && xiangseCount > 0 {
                format = .mixed
            } else if xiangseCount > 0 {
                format = .xiangseJSON
            } else {
                format = .legadoJSON
            }
            return SourceImportReport(format: format, sources: results, warnings: warnings)
        }

        // Case B: Single dictionary
        if let dict = jsonObj as? [String: Any] {
            if isLegadoDict(dict), let source = decodeLegado(dict) {
                return SourceImportReport(format: .legadoJSON, sources: [source])
            }
            if isXiangseDict(dict), let source = convertXiangseDict(dict, fallbackUrl: nil) {
                return SourceImportReport(format: fromXBS ? .xiangseXBS : .xiangseJSON, sources: [source])
            }
            // Case C: Xiangse dictionary keyed by sourceUrl or sourceName:
            // { "https://site.com": { "sourceName": "...", ... } } or { "书源名": { "sourceUrl": "...", ... } }
            var byUrl: [String: BookSource] = [:]
            var duplicateCount = 0
            var warnings: [String] = []
            for (key, value) in dict {
                if let subDict = value as? [String: Any], isXiangseDict(subDict) {
                    if let source = convertXiangseDict(subDict, fallbackUrl: key, fallbackName: key) {
                        if let existing = byUrl[source.bookSourceUrl] {
                            duplicateCount += 1
                            if shouldPrefer(source, over: existing) {
                                byUrl[source.bookSourceUrl] = source
                            }
                        } else {
                            byUrl[source.bookSourceUrl] = source
                        }
                    } else {
                        warnings.append("书源 \(key) 转换失败")
                    }
                }
            }
            if !byUrl.isEmpty {
                if duplicateCount > 0 {
                    warnings.insert("已自动合并 \(duplicateCount) 条同域名重复书源（优先保留已启用且规则完整的条目）", at: 0)
                }
                let sorted = byUrl.values.sorted { lhs, rhs in
                    if lhs.enabled != rhs.enabled { return lhs.enabled && !rhs.enabled }
                    if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                    return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
                }
                return SourceImportReport(
                    format: fromXBS ? .xiangseXBS : .xiangseJSON,
                    sources: sorted,
                    warnings: warnings
                )
            }
        }

        return nil
    }

    private static func shouldPrefer(_ candidate: BookSource, over existing: BookSource) -> Bool {
        if candidate.enabled != existing.enabled { return candidate.enabled }
        let candScore = ruleCompletenessScore(candidate)
        let existScore = ruleCompletenessScore(existing)
        if candScore != existScore { return candScore > existScore }
        return candidate.weight > existing.weight
    }

    private static func ruleCompletenessScore(_ source: BookSource) -> Int {
        var score = 0
        if let s = source.searchUrl, !s.isEmpty { score += 1 }
        if let list = source.ruleSearch?.bookList, !list.isEmpty { score += 1 }
        if let toc = source.ruleToc?.chapterList, !toc.isEmpty { score += 1 }
        if let content = source.ruleContent?.content, !content.isEmpty { score += 1 }
        return score
    }

    private static func isLegadoDict(_ dict: [String: Any]) -> Bool {
        dict["bookSourceUrl"] != nil || dict["bookSourceName"] != nil
    }

    private static func isXiangseDict(_ dict: [String: Any]) -> Bool {
        dict["sourceName"] != nil
            || dict["searchBook"] != nil
            || dict["bookDetail"] != nil
            || dict["chapterList"] != nil
            || dict["chapters"] != nil
            || dict["chapterContent"] != nil
    }

    private static func decodeLegado(_ dict: [String: Any]) -> BookSource? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        return try? JSONDecoder().decode(BookSource.self, from: data)
    }

    // MARK: - 香色闺阁 -> Legado 3.0 Converter

    private static func parseFlexibleBool(_ value: Any?, defaultValue: Bool) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.intValue != 0 }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: break
            }
        }
        return defaultValue
    }

    private static func parseFlexibleInt(_ value: Any?, defaultValue: Int) -> Int {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String, let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return i
        }
        return defaultValue
    }

    private static func convertXiangseDict(_ dict: [String: Any], fallbackUrl: String?, fallbackName: String? = nil) -> BookSource? {
        let searchDict = dict["searchBook"] as? [String: Any]
        let detailDict = dict["bookDetail"] as? [String: Any]
        let chaptersDict = (dict["chapterList"] as? [String: Any])
            ?? (dict["chapters"] as? [String: Any])
        let contentDict = (dict["chapterContent"] as? [String: Any])
            ?? (dict["content"] as? [String: Any])

        let rawUrl = (dict["sourceUrl"] as? String)
            ?? (dict["host"] as? String)
            ?? (searchDict?["host"] as? String)
            ?? (chaptersDict?["host"] as? String)
            ?? (contentDict?["host"] as? String)
            ?? fallbackUrl
            ?? ""
        let sourceUrl = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceUrl.isEmpty else { return nil }

        let rawName = (dict["sourceName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sourceName: String = {
            if let rawName, !rawName.isEmpty { return rawName }
            if let fallbackName, !fallbackName.isEmpty { return fallbackName }
            return sourceUrl
        }()
        let enabled = parseFlexibleBool(dict["enable"], defaultValue: true)
        let weight = parseFlexibleInt(dict["weight"], defaultValue: 0)
        let rawSourceTypeStr = (dict["sourceType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let group = rawSourceTypeStr.isEmpty ? "香色闺阁" : "香色闺阁,\(rawSourceTypeStr)"

        // Headers (top-level or fallback to searchBook.httpHeaders)
        var headers: [String: String] = [:]
        if let h = (dict["httpHeaders"] as? [String: Any]) ?? (searchDict?["httpHeaders"] as? [String: Any]) {
            for (k, v) in h { headers[k] = "\(v)" }
        }
        let headerString: String? = {
            guard !headers.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: headers),
                  let str = String(data: data, encoding: .utf8) else { return nil }
            return str
        }()

        // Search rule & URL
        let searchUrl = buildLegadoRequestURL(from: searchDict, defaultHost: sourceUrl)
        let ruleSearch = searchDict.map { sd in
            SearchRule(
                bookList: convertXBSRule(sd["list"] as? String),
                name: convertXBSRule(sd["bookName"] as? String),
                author: convertXBSRule(sd["author"] as? String),
                intro: convertXBSRule(sd["desc"] as? String),
                kind: convertXBSRule(sd["cat"] as? String),
                lastChapter: convertXBSRule(sd["lastChapterTitle"] as? String),
                bookUrl: convertXBSRule((sd["detailUrl"] as? String) ?? (sd["url"] as? String)),
                coverUrl: convertXBSRule(sd["cover"] as? String),
                wordCount: convertXBSRule(sd["wordCount"] as? String)
            )
        }

        // Book detail rule
        let ruleBookInfo = detailDict.map { dd in
            BookInfoRule(
                name: convertXBSRule(dd["bookName"] as? String),
                author: convertXBSRule(dd["author"] as? String),
                intro: convertXBSRule(dd["desc"] as? String),
                kind: convertXBSRule(dd["cat"] as? String),
                lastChapter: convertXBSRule(dd["lastChapterTitle"] as? String),
                coverUrl: convertXBSRule(dd["cover"] as? String),
                tocUrl: convertXBSRule(dd["catalogUrl"] as? String),
                wordCount: convertXBSRule(dd["wordCount"] as? String)
            )
        }

        // Chapters / TOC rule (`chapterList` in standard .xbs, or `chapters` in custom JSON)
        let ruleToc = chaptersDict.map { cd in
            TocRule(
                chapterList: convertXBSRule(cd["list"] as? String),
                chapterName: convertXBSRule(cd["title"] as? String),
                chapterUrl: convertXBSRule(cd["url"] as? String),
                nextTocUrl: convertXBSRule(cd["nextPageUrl"] as? String)
            )
        }

        // Content rule (`chapterContent` or `content`)
        let ruleContent = contentDict.map { ct in
            ContentRule(
                content: convertXBSRule((ct["content"] as? String) ?? (ct["text"] as? String)),
                nextContentUrl: convertXBSRule(ct["nextPageUrl"] as? String)
            )
        }

        var commentParts = ["由香色闺阁书源自动转换"]
        if let author = (dict["author"] as? String) ?? (dict["authorId"] as? String), !author.isEmpty {
            commentParts.append("原作者: \(author)")
        }
        if let desc = dict["desc"] as? String, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commentParts.append(desc.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let comment = commentParts.joined(separator: " · ")

        let rawSourceType = rawSourceTypeStr.lowercased()
        let mappedType: Int
        if rawSourceType.contains("comic") || rawSourceType.contains("image") || rawSourceType.contains("漫画") || rawSourceType.contains("图片") {
            mappedType = 2
        } else if rawSourceType.contains("audio") || rawSourceType.contains("听书") || rawSourceType.contains("音频") {
            mappedType = 1
        } else if rawSourceType.contains("video") || rawSourceType.contains("视频") || rawSourceType.contains("影视") {
            mappedType = 3
        } else {
            mappedType = 0
        }

        return BookSource(
            bookSourceUrl: sourceUrl,
            bookSourceName: sourceName,
            bookSourceGroup: group,
            bookSourceType: mappedType,
            enabled: enabled,
            header: headerString,
            bookSourceComment: comment,
            weight: weight,
            searchUrl: searchUrl,
            ruleSearch: ruleSearch,
            ruleBookInfo: ruleBookInfo,
            ruleToc: ruleToc,
            ruleContent: ruleContent
        )
    }

    private static func mapXiangseEncoding(_ raw: Any?) -> String? {
        guard let raw else { return nil }
        let str = "\(raw)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !str.isEmpty else { return nil }
        switch str.lowercased() {
        case "2147485234", "gb18030", "gb_18030_2000":
            return "gb18030"
        case "2147485232", "2147485233", "gbk", "gb2312":
            return "gbk"
        case "4", "utf8", "utf-8":
            return "utf-8"
        case "2147486211", "big5":
            return "big5"
        default:
            return Int(str) == nil ? str : nil
        }
    }

    private static func replaceXiangsePlaceholders(_ input: String) -> String {
        // Order matters: replace `%@keyWord` and `%@pageIndex` BEFORE bare `%@`!
        input
            .replacingOccurrences(of: "%@keyWord", with: "{{key}}")
            .replacingOccurrences(of: "%keyWord", with: "{{key}}")
            .replacingOccurrences(of: "%@pageIndex", with: "{{page}}")
            .replacingOccurrences(of: "%pageIndex", with: "{{page}}")
            .replacingOccurrences(of: "%@page", with: "{{page}}")
            .replacingOccurrences(of: "%@", with: "{{key}}")
    }

    private static func buildLegadoRequestURL(from dict: [String: Any]?, defaultHost: String) -> String? {
        guard let dict else { return nil }
        let reqInfo = ((dict["requestInfo"] as? String) ?? (dict["url"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reqInfo.isEmpty else { return nil }

        // Preserve @js: dynamic requestInfo rules directly
        if reqInfo.hasPrefix("@js:") {
            return reqInfo
        }

        // Normalize香色 placeholders (`%@keyWord` / `%keyWord` / `%@pageIndex` / `%@`) -> Legado `{{key}}` / `{{page}}`
        var url = replaceXiangsePlaceholders(reqInfo)

        if !url.hasPrefix("http://") && !url.hasPrefix("https://") {
            let effectiveHost = (dict["host"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = (effectiveHost?.isEmpty == false ? effectiveHost! : defaultHost)
            let host = base.hasSuffix("/") ? String(base.dropLast()) : base
            let path = url.hasPrefix("/") ? url : "/\(url)"
            url = host + path
        }

        var option: [String: Any] = [:]
        if parseFlexibleBool(dict["POST"], defaultValue: false) {
            option["method"] = "POST"
        }
        if let params = dict["httpParams"] as? [String: Any], !params.isEmpty {
            let body = params.map { k, v -> String in
                let val = replaceXiangsePlaceholders("\(v)")
                return "\(k)=\(val)"
            }.joined(separator: "&")
            option["body"] = body
            if option["method"] == nil { option["method"] = "POST" }
        }
        if let enc = mapXiangseEncoding(dict["encoding"])
            ?? mapXiangseEncoding(dict["requestParamsEncode"])
            ?? mapXiangseEncoding(dict["responseEncode"]) {
            option["charset"] = enc
        }

        if option.isEmpty {
            return url
        }
        if let data = try? JSONSerialization.data(withJSONObject: option),
           let optJson = String(data: data, encoding: .utf8) {
            return "\(url),\(optJson)"
        }
        return url
    }

    /// Converts香色闺阁 selector expressions into Legado-compatible rules.
    private static func convertXBSRule(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "|" else {
            return nil
        }
        // Already XPath
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("./") || trimmed.hasPrefix("@XPath:") {
            return trimmed
        }
        // Xiangse JSONPath (`@json:` or `$.`)
        if trimmed.hasPrefix("@json:") || trimmed.hasPrefix("$.") {
            return trimmed
        }
        // Xiangse CSS prefix `@css:`
        if trimmed.hasPrefix("@css:") {
            return trimmed
        }
        return trimmed
    }

    // MARK: - 香色闺阁 XXTEA (.xbs) Codec

    /// Fixed 16-byte XXTEA key used by 香色闺阁 `.xbs` archives.
    private static let xiangseXXTEAKeyBytes: [UInt8] = [
        0xe5, 0x87, 0xbc, 0xe8,
        0xa4, 0x86, 0xe6, 0xbb,
        0xbf, 0xe9, 0x87, 0x91,
        0xe6, 0xba, 0xa1, 0xe5
    ]

    private static func xiangseXXTEAKeyWords() -> [UInt32] {
        var words: [UInt32] = []
        words.reserveCapacity(4)
        for i in 0..<4 {
            let base = i * 4
            let b0 = UInt32(xiangseXXTEAKeyBytes[base])
            let b1 = UInt32(xiangseXXTEAKeyBytes[base + 1]) << 8
            let b2 = UInt32(xiangseXXTEAKeyBytes[base + 2]) << 16
            let b3 = UInt32(xiangseXXTEAKeyBytes[base + 3]) << 24
            words.append(b0 | b1 | b2 | b3)
        }
        return words
    }

    /// Decrypts a standard 香色闺阁 XXTEA-encrypted `.xbs` file into UTF-8 JSON data.
    public static func decryptXiangseXBS(_ data: Data) -> Data? {
        guard data.count >= 8, data.count % 4 == 0 else { return nil }
        let nWords = data.count / 4
        var v = [UInt32](repeating: 0, count: nWords)
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            v.withUnsafeMutableBytes { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                memcpy(dst, base, data.count)
            }
        }
        // Ensure little-endian interpretation on all architectures
        for i in 0..<nWords {
            v[i] = UInt32(littleEndian: v[i])
        }

        let k = xiangseXXTEAKeyWords()

        let delta: UInt32 = 0x9E3779B9
        let n = nWords - 1
        let q = UInt32(6 + 52 / nWords)
        var sum = q &* delta

        v.withUnsafeMutableBufferPointer { ptr in
            var y = ptr[0]
            var z: UInt32
            let k0 = k[0], k1 = k[1], k2 = k[2], k3 = k[3]

            @inline(__always)
            func keyWord(_ index: Int) -> UInt32 {
                switch index & 3 {
                case 0: return k0
                case 1: return k1
                case 2: return k2
                default: return k3
                }
            }

            while sum != 0 {
                let e = Int((sum >> 2) & 3)
                var p = n
                while p > 0 {
                    z = ptr[p - 1]
                    let lhs = ((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))
                    let rhs = (sum ^ y) &+ (keyWord((p & 3) ^ e) ^ z)
                    ptr[p] = ptr[p] &- (lhs ^ rhs)
                    y = ptr[p]
                    p -= 1
                }
                z = ptr[n]
                let lhs0 = ((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))
                let rhs0 = (sum ^ y) &+ (keyWord(e) ^ z)
                ptr[0] = ptr[0] &- (lhs0 ^ rhs0)
                y = ptr[0]
                sum = sum &- delta
            }
        }

        let maxPlainLen = UInt32(data.count - 4)
        let plainLen = v[n]
        guard plainLen <= maxPlainLen,
              plainLen >= (maxPlainLen >= 3 ? maxPlainLen - 3 : 0) else {
            return nil
        }

        for i in 0..<nWords {
            v[i] = v[i].littleEndian
        }
        return v.withUnsafeBytes { rawBuf in
            Data(rawBuf.prefix(Int(plainLen)))
        }
    }

    /// Encrypts raw JSON data into the standard 香色闺阁 XXTEA `.xbs` binary format.
    public static func encryptXiangseXBS(_ plainData: Data) -> Data {
        let plainLen = plainData.count
        let paddedWords = (plainLen + 3) / 4
        let nWords = paddedWords + 1
        var v = [UInt32](repeating: 0, count: nWords)
        plainData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            v.withUnsafeMutableBytes { dstBuf in
                guard let dst = dstBuf.baseAddress else { return }
                memcpy(dst, base, plainLen)
            }
        }
        for i in 0..<paddedWords {
            v[i] = UInt32(littleEndian: v[i])
        }
        v[paddedWords] = UInt32(plainLen)

        let k = xiangseXXTEAKeyWords()

        let delta: UInt32 = 0x9E3779B9
        let n = nWords - 1
        var q = 6 + 52 / nWords
        var sum: UInt32 = 0

        v.withUnsafeMutableBufferPointer { ptr in
            var z = ptr[n]
            var y: UInt32
            while q > 0 {
                q -= 1
                sum = sum &+ delta
                let e = Int((sum >> 2) & 3)
                for p in 0..<n {
                    y = ptr[p + 1]
                    let lhs = ((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))
                    let rhs = (sum ^ y) &+ (k[(p & 3) ^ e] ^ z)
                    ptr[p] = ptr[p] &+ (lhs ^ rhs)
                    z = ptr[p]
                }
                y = ptr[0]
                let lhsN = ((z >> 5) ^ (y << 2)) &+ ((y >> 3) ^ (z << 4))
                let rhsN = (sum ^ y) &+ (k[(n & 3) ^ e] ^ z)
                ptr[n] = ptr[n] &+ (lhsN ^ rhsN)
                z = ptr[n]
            }
        }

        for i in 0..<nWords {
            v[i] = v[i].littleEndian
        }
        return v.withUnsafeBytes { Data($0) }
    }

    // MARK: - Binary / Compression Helpers

    private static func decompressIfPossible(_ data: Data) -> Data? {
        guard data.count > 2 else { return nil }
        // Strip gzip header (1f 8b) if present, or try raw zlib
        let bytes = [UInt8](data)
        let payload: Data
        if bytes[0] == 0x1F && bytes[1] == 0x8B && data.count > 10 {
            // Skip minimal 10-byte gzip header (handles standard gzip)
            payload = data.subdata(in: 10..<data.count)
        } else if bytes[0] == 0x78 && data.count > 2 {
            // Standard zlib header (2 bytes)
            payload = data.subdata(in: 2..<data.count)
        } else {
            payload = data
        }

        let dstCapacity = max(data.count * 12, 65_536)
        var dstBuffer = [UInt8](repeating: 0, count: dstCapacity)
        let decodedSize = payload.withUnsafeBytes { srcPtr -> Int in
            guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(
                &dstBuffer, dstCapacity,
                base, payload.count,
                nil, COMPRESSION_ZLIB
            )
        }
        guard decodedSize > 0 else { return nil }
        return Data(dstBuffer.prefix(decodedSize))
    }

    private static func extractEmbeddedJSON(from data: Data) -> Data? {
        // Look for first `{` or `[` and matching last `}` or `]`
        let bytes = [UInt8](data)
        if let start = bytes.firstIndex(where: { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") }),
           let end = bytes.lastIndex(where: { $0 == UInt8(ascii: "}") || $0 == UInt8(ascii: "]") }),
           start < end {
            return data.subdata(in: start..<(end + 1))
        }
        return nil
    }
}
