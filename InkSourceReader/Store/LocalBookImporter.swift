import Foundation
import Compression
import CryptoKit
import BookSourceEngine

/// Imports local `.txt` and `.epub` books with zero third-party dependencies:
/// - `.txt`: UTF-8 / UTF-16 / GB18030 / Big5 auto-decoding + smart Chinese/English chapter splitting
/// - `.epub`: Pure-Swift ZIP (`Compression`) + EPUB 2/3 OPF/NCX/NAV parser + cover image extraction
/// - Computes KOReader-compatible `partialMD5` and preserves the original file for WebDAV / KOSync.
enum LocalBookImporter {
    static let localSourceUrl = "local://txt"
    static let localEpubSourceUrl = "local://epub"

    // MARK: - Unified Entry Points

    static func importBook(from url: URL, storage: StorageManager = .shared) throws -> BookshelfBook {
        let data = try Data(contentsOf: url)
        return try importBook(data: data, fileName: url.lastPathComponent, storage: storage)
    }

    static func importBook(data: Data, fileName: String, storage: StorageManager = .shared) throws -> BookshelfBook {
        let ext = (fileName as NSString).pathExtension.lowercased()
        if ext == "epub" || isZipData(data) {
            return try importEPUB(data: data, fileName: fileName, storage: storage)
        }
        return try importTXT(data: data, fileName: fileName, storage: storage)
    }

    static func importTXT(from url: URL, storage: StorageManager = .shared) throws -> BookshelfBook {
        let data = try Data(contentsOf: url)
        return try importTXT(data: data, fileName: url.lastPathComponent, storage: storage)
    }

    static func importTXT(data: Data, fileName: String, storage: StorageManager = .shared) throws -> BookshelfBook {
        guard !data.isEmpty else {
            throw BookSourceError.parseFailure("TXT 文件内容为空")
        }

        let rawText = decodeText(data)
        let title = ((fileName as NSString).deletingPathExtension)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bookName = title.isEmpty ? "未命名本地书籍" : title
        let bookId = "local-\(UUID().uuidString)"
        let normalizedFileName = fileName.isEmpty ? "\(bookName).txt" : fileName

        storage.saveLocalBookOriginal(data, fileName: normalizedFileName, for: bookId)
        let partialMD5 = koreaderPartialMD5(of: data)

        let parsedChapters = splitChapters(in: rawText)
        var chapterInfos: [ChapterInfo] = []
        var charCounts: [Int] = []
        chapterInfos.reserveCapacity(parsedChapters.count)
        charCounts.reserveCapacity(parsedChapters.count)

        for (idx, item) in parsedChapters.enumerated() {
            storage.saveCachedChapter(item.body, bookId: bookId, chapterIndex: idx)
            chapterInfos.append(ChapterInfo(
                index: idx,
                title: item.title,
                url: "\(localSourceUrl)/\(bookId)/\(idx)"
            ))
            // Use UTF-8 byte count so TXT percentage closely matches X3 / CrossPoint byte offsets
            charCounts.append(max(1, item.title.utf8.count + item.body.utf8.count + 4))
        }

        let introPreview = String(parsedChapters.first?.body.prefix(120) ?? "")
        return BookshelfBook(
            id: bookId,
            name: bookName,
            author: "本地导入",
            intro: introPreview.isEmpty ? nil : introPreview,
            kind: "本地 TXT",
            coverUrl: nil,
            bookUrl: "\(localSourceUrl)/\(bookId)",
            tocUrl: "\(localSourceUrl)/\(bookId)/toc",
            sourceUrl: localSourceUrl,
            sourceName: "本地书籍",
            lastChapterTitle: chapterInfos.last?.title,
            chapters: chapterInfos,
            currentChapterIndex: 0,
            currentCharOffset: 0,
            isDemoBook: false,
            localFileName: normalizedFileName,
            localFileSize: Int64(data.count),
            koSyncPartialMD5: partialMD5,
            chapterCharCounts: charCounts
        )
    }

    // MARK: - Native EPUB Importer (EPUB 2 & EPUB 3)

    static func importEPUB(data: Data, fileName: String, storage: StorageManager = .shared) throws -> BookshelfBook {
        guard !data.isEmpty else {
            throw BookSourceError.parseFailure("EPUB 文件内容为空")
        }

        let archive = try MiniZipArchive(data: data)
        guard let containerData = archive.extractEntry(named: "META-INF/container.xml") else {
            throw BookSourceError.parseFailure("无效的 EPUB：缺少 META-INF/container.xml")
        }

        let opfPath = EPUBContainerParser.parseRootFilePath(from: containerData)
        guard let opfPath, !opfPath.isEmpty,
              let opfData = archive.extractEntry(named: opfPath) else {
            throw BookSourceError.parseFailure("无效的 EPUB：无法读取 OPF 目录文件")
        }

        let opfBaseDir = (opfPath as NSString).deletingLastPathComponent
        let opf = EPUBOPFParser.parse(data: opfData)

        let fallbackTitle = ((fileName as NSString).deletingPathExtension)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bookName = opf.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? (fallbackTitle.isEmpty ? "未命名 EPUB" : fallbackTitle)
        let author = opf.author?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "本地导入"
        let bookId = "epub-\(UUID().uuidString)"
        let normalizedFileName = fileName.isEmpty ? "\(bookName).epub" : fileName

        storage.saveLocalBookOriginal(data, fileName: normalizedFileName, for: bookId)
        let partialMD5 = koreaderPartialMD5(of: data)

        // Extract cover image if present
        var coverUrlString: String?
        if let coverHref = opf.resolvedCoverHref() {
            let coverZipPath = resolveRelativePath(baseDir: opfBaseDir, relative: coverHref)
            if let coverData = archive.extractEntry(named: coverZipPath), !coverData.isEmpty,
               storage.saveCoverImage(coverData, for: bookId) != nil {
                coverUrlString = storage.localCoverReference(for: bookId)
            }
        }

        // Build href -> chapter title map from NCX / EPUB3 Nav
        var titleByNormalizedHref: [String: String] = [:]
        if let navItem = opf.manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navZipPath = resolveRelativePath(baseDir: opfBaseDir, relative: navItem.href)
            if let navData = archive.extractEntry(named: navZipPath) {
                let navDir = (navZipPath as NSString).deletingLastPathComponent
                let navMap = EPUBNavParser.parse(data: navData, baseDir: navDir)
                for (k, v) in navMap { titleByNormalizedHref[k] = v }
            }
        }
        if titleByNormalizedHref.isEmpty,
           let ncxItem = opf.manifest.values.first(where: {
               $0.mediaType.contains("dtbncx") || $0.href.lowercased().hasSuffix(".ncx")
           }) {
            let ncxZipPath = resolveRelativePath(baseDir: opfBaseDir, relative: ncxItem.href)
            if let ncxData = archive.extractEntry(named: ncxZipPath) {
                let ncxDir = (ncxZipPath as NSString).deletingLastPathComponent
                let ncxMap = EPUBNCXParser.parse(data: ncxData, baseDir: ncxDir)
                for (k, v) in ncxMap { titleByNormalizedHref[k] = v }
            }
        }

        // Extract spine chapters in reading order, preserving 1-based DocFragment spine indices
        var chapterInfos: [ChapterInfo] = []
        var charCounts: [Int] = []
        var spineIndices: [Int] = []
        var introPreview = opf.bookDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        for (spinePos, idref) in opf.spineItemRefs.enumerated() {
            guard let item = opf.manifest[idref] else { continue }
            let lowerMedia = item.mediaType.lowercased()
            let lowerHref = item.href.lowercased()
            guard lowerMedia.contains("html") || lowerMedia.contains("xml")
                    || lowerHref.hasSuffix(".xhtml") || lowerHref.hasSuffix(".html") || lowerHref.hasSuffix(".htm") else {
                continue
            }
            let entryPath = resolveRelativePath(baseDir: opfBaseDir, relative: item.href)
            guard let htmlData = archive.extractEntry(named: entryPath) else { continue }
            let html = decodeText(htmlData)
            let extracted = extractEPUBHTMLText(html)
            let cleanedBody = extracted.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedBody.isEmpty else { continue }

            let normalizedPath = normalizeZipPath(entryPath)
            let title = titleByNormalizedHref[normalizedPath]
                ?? extracted.heading?.nonEmpty
                ?? "第 \(chapterInfos.count + 1) 章"

            let idx = chapterInfos.count
            storage.saveCachedChapter(cleanedBody, bookId: bookId, chapterIndex: idx)
            chapterInfos.append(ChapterInfo(
                index: idx,
                title: title,
                url: "\(localEpubSourceUrl)/\(bookId)/\(idx)"
            ))
            charCounts.append(max(1, cleanedBody.utf8.count))
            spineIndices.append(spinePos + 1)

            if introPreview.isEmpty {
                introPreview = String(cleanedBody.prefix(120))
            }
        }

        guard !chapterInfos.isEmpty else {
            throw BookSourceError.parseFailure("EPUB 未能解析出可阅读的文本章节（可能为纯图片或加密书籍）")
        }

        return BookshelfBook(
            id: bookId,
            name: bookName,
            author: author,
            intro: introPreview.isEmpty ? nil : introPreview,
            kind: "本地 EPUB",
            coverUrl: coverUrlString,
            bookUrl: "\(localEpubSourceUrl)/\(bookId)",
            tocUrl: "\(localEpubSourceUrl)/\(bookId)/toc",
            sourceUrl: localEpubSourceUrl,
            sourceName: "本地书籍",
            lastChapterTitle: chapterInfos.last?.title,
            chapters: chapterInfos,
            currentChapterIndex: 0,
            currentCharOffset: 0,
            isDemoBook: false,
            localFileName: normalizedFileName,
            localFileSize: Int64(data.count),
            koSyncPartialMD5: partialMD5,
            chapterCharCounts: charCounts,
            chapterSpineIndices: spineIndices
        )
    }

    // MARK: - Export Cached Online Book as TXT (for WebDAV -> X3)

    struct ExportedBookPayload: Sendable {
        let data: Data
        let fileName: String
        let partialMD5: String
        let chapterCharCounts: [Int]
        let exportedChapterCount: Int
    }

    /// Exports either the preserved original file (for local TXT/EPUB) or a merged UTF-8 TXT
    /// built from cached chapters (for online source books) ready to upload to WebDAV / X3.
    static func prepareExportPayload(
        for book: BookshelfBook,
        storage: StorageManager = .shared
    ) throws -> ExportedBookPayload {
        // 1. If we already have the preserved original file, upload it losslessly
        if let origURL = storage.localBookOriginalURL(for: book.id, fileName: book.localFileName),
           let data = try? Data(contentsOf: origURL),
           !data.isEmpty {
            let fileName = book.localFileName?.nonEmpty ?? origURL.lastPathComponent
            let md5 = book.koSyncPartialMD5 ?? koreaderPartialMD5(of: data)
            return ExportedBookPayload(
                data: data,
                fileName: fileName,
                partialMD5: md5,
                chapterCharCounts: book.chapterCharCounts,
                exportedChapterCount: book.chapters.count
            )
        }

        // 2. Otherwise assemble a clean UTF-8 TXT from all cached chapters
        var buffer = ""
        buffer.reserveCapacity(128 * 1024)
        var counts: [Int] = []
        counts.reserveCapacity(book.chapters.count)
        var exportedCount = 0

        for (idx, chapter) in book.chapters.enumerated() {
            if let cached = storage.loadCachedChapter(bookId: book.id, chapterIndex: idx) {
                let cleaned = BookTextFilterEngine.apply(rules: book.textFilterRules, to: cached)
                if !buffer.isEmpty {
                    buffer.append("\n\n")
                }
                buffer.append(chapter.title)
                buffer.append("\n\n")
                buffer.append(cleaned)
                counts.append(max(1, chapter.title.utf8.count + cleaned.utf8.count + 4))
                exportedCount += 1
            } else {
                counts.append(0)
            }
        }

        guard exportedCount > 0, let data = buffer.data(using: .utf8) else {
            throw BookSourceError.parseFailure("该书尚无已缓存章节，请先在阅读页缓存章节后再同步到坚果云")
        }

        let safeTitle = book.name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = book.localFileName?.nonEmpty ?? "\(safeTitle.isEmpty ? "book" : safeTitle).txt"
        storage.saveLocalBookOriginal(data, fileName: fileName, for: book.id)
        let md5 = koreaderPartialMD5(of: data)

        return ExportedBookPayload(
            data: data,
            fileName: fileName,
            partialMD5: md5,
            chapterCharCounts: counts,
            exportedChapterCount: exportedCount
        )
    }

    // MARK: - KOReader Standard Document Hashes

    /// Exact KOReader `util.partialMD5` algorithm:
    /// Hashes up to 12 chunks of 1024 bytes at offsets:
    /// `i = -1` -> `0`, `i = 0..10` -> `1024 << (2 * i)`.
    static func koreaderPartialMD5(of data: Data) -> String {
        let step = 1024
        let chunkSize = 1024
        var hasher = Insecure.MD5()
        let totalCount = data.count

        for i in -1...10 {
            let offset = (i == -1) ? 0 : (step << (2 * i))
            if offset >= totalCount { break }
            let end = min(totalCount, offset + chunkSize)
            if end > offset {
                let slice = data.subdata(in: offset..<end)
                hasher.update(data: slice)
            } else {
                break
            }
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func md5Hex(_ text: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Encoding Auto-Detection

    private static func isZipData(_ data: Data) -> Bool {
        data.count >= 4
            && data[data.startIndex] == 0x50
            && data[data.startIndex + 1] == 0x4B
            && (data[data.startIndex + 2] == 0x03 || data[data.startIndex + 2] == 0x05)
    }

    private static func decodeText(_ data: Data) -> String {
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.startIndex + 1]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                if let utf16 = String(data: data, encoding: .utf16) {
                    return utf16
                }
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return SourceHTTPClient.decodeText(data: data, preferredCharset: "GB18030", contentType: nil)
    }

    // MARK: - Smart Chapter Splitting (TXT)

    private static func splitChapters(in text: String) -> [(title: String, body: String)] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        let pattern = "^\\s*(?:第[零一二三四五六七八九十百千万两0-9]{1,9}[章节回卷集部篇话](?:\\s+.*|[:：].*|$)|(?:楔子|序章|序言|前言|引言|尾声|后记|番外.*)|Chapter\\s+[0-9]+.*)$"
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])

        var sections: [(title: String, body: String)] = []
        var currentTitle: String? = nil
        var currentLines: [String] = []

        func flushSection() {
            let body = currentLines
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            if !body.isEmpty {
                let heading = currentTitle ?? (sections.isEmpty ? "序言" : "第 \(sections.count + 1) 节")
                sections.append((heading, body))
            }
            currentLines = []
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed.count <= 45,
               let regex,
               regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)) != nil {
                flushSection()
                currentTitle = trimmed
            } else {
                currentLines.append(line)
            }
        }
        flushSection()

        if sections.count <= 1, let only = sections.first, only.body.count > 6000 {
            return chunkText(only.body, maxChars: 4000)
        }
        if sections.isEmpty {
            return [("正文", normalized.trimmingCharacters(in: .whitespacesAndNewlines))]
        }
        return sections
    }

    private static func chunkText(_ text: String, maxChars: Int) -> [(title: String, body: String)] {
        let paragraphs = text.components(separatedBy: "\n").filter { !$0.isEmpty }
        var chunks: [(title: String, body: String)] = []
        var buffer: [String] = []
        var count = 0

        for para in paragraphs {
            buffer.append(para)
            count += para.count
            if count >= maxChars {
                chunks.append(("第 \(chunks.count + 1) 节", buffer.joined(separator: "\n")))
                buffer = []
                count = 0
            }
        }
        if !buffer.isEmpty {
            chunks.append(("第 \(chunks.count + 1) 节", buffer.joined(separator: "\n")))
        }
        return chunks
    }

    // MARK: - EPUB Path & HTML Helpers

    private static func resolveRelativePath(baseDir: String, relative: String) -> String {
        let strippedFragment = relative.components(separatedBy: "#").first ?? relative
        let decoded = strippedFragment.removingPercentEncoding ?? strippedFragment
        if baseDir.isEmpty || baseDir == "." {
            return normalizeZipPath(decoded)
        }
        return normalizeZipPath("\(baseDir)/\(decoded)")
    }

    fileprivate static func normalizeZipPath(_ path: String) -> String {
        let components = path.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
        var stack: [Substring] = []
        for comp in components {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(comp)
            }
        }
        return stack.joined(separator: "/")
    }

    private static let headScriptStyleRegex = try? NSRegularExpression(
        pattern: "<(head|script|style|svg)[^>]*>[\\s\\S]*?</\\1>",
        options: [.caseInsensitive]
    )
    private static let headingRegex = try? NSRegularExpression(
        pattern: "<h[1-3][^>]*>([\\s\\S]*?)</h[1-3]>",
        options: [.caseInsensitive]
    )
    private static let blockBreakRegex = try? NSRegularExpression(
        pattern: "</?(?:p|div|br|h[1-6]|li|tr|blockquote|section|article|hr)[^>]*>",
        options: [.caseInsensitive]
    )
    private static let anyTagRegex = try? NSRegularExpression(
        pattern: "<[^>]+>",
        options: []
    )

    private static func extractEPUBHTMLText(_ html: String) -> (heading: String?, body: String) {
        var text = html
        if let r = headScriptStyleRegex {
            text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
        }

        var heading: String?
        if let hr = headingRegex,
           let match = hr.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
           let range = Range(match.range(at: 1), in: text) {
            let rawHeading = String(text[range])
            let stripped = stripTagsAndDecode(rawHeading).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty && stripped.count <= 60 {
                heading = stripped
            }
        }

        if let br = blockBreakRegex {
            text = br.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "\n")
        }
        let plain = stripTagsAndDecode(text)
        let lines = plain
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return (heading, lines.joined(separator: "\n"))
    }

    private static func stripTagsAndDecode(_ raw: String) -> String {
        var text = raw
        if let r = anyTagRegex {
            text = r.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "")
        }
        return text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&hellip;", with: "…")
            .replacingOccurrences(of: "&ldquo;", with: "“")
            .replacingOccurrences(of: "&rdquo;", with: "”")
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Pure-Swift Minimal ZIP Reader (Stored + Deflate via Apple Compression)

private final class MiniZipArchive {
    struct Entry {
        let name: String
        let compressionMethod: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private let data: Data
    private var entriesByPath: [String: Entry] = [:]

    init(data: Data) throws {
        self.data = data
        try parseCentralDirectory()
    }

    func extractEntry(named path: String) -> Data? {
        let normalized = LocalBookImporter.normalizeZipPath(path)
        let entry = entriesByPath[normalized]
            ?? entriesByPath.first(where: { $0.key.caseInsensitiveCompare(normalized) == .orderedSame })?.value
        guard let entry else { return nil }
        return readEntryData(entry)
    }

    private func parseCentralDirectory() throws {
        let count = data.count
        guard count >= 22 else {
            throw BookSourceError.parseFailure("压缩包格式无效")
        }

        // Locate End of Central Directory (0x06054b50) searching backwards from end (up to 65KB comment)
        let searchLimit = max(0, count - 65_557)
        var eocdOffset = -1
        var i = count - 22
        while i >= searchLimit {
            if readUInt32LE(at: i) == 0x06054b50 {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard eocdOffset >= 0 else {
            throw BookSourceError.parseFailure("未找到 EPUB ZIP 目录索引")
        }

        let totalEntries = Int(readUInt16LE(at: eocdOffset + 10))
        let cdOffset = Int(readUInt32LE(at: eocdOffset + 16))
        guard cdOffset >= 0 && cdOffset < count else {
            throw BookSourceError.parseFailure("EPUB ZIP 目录偏移越界")
        }

        var cursor = cdOffset
        for _ in 0..<totalEntries {
            guard cursor + 46 <= count, readUInt32LE(at: cursor) == 0x02014b50 else { break }
            let method = readUInt16LE(at: cursor + 10)
            let compSize = Int(readUInt32LE(at: cursor + 20))
            let uncompSize = Int(readUInt32LE(at: cursor + 24))
            let nameLen = Int(readUInt16LE(at: cursor + 28))
            let extraLen = Int(readUInt16LE(at: cursor + 30))
            let commentLen = Int(readUInt16LE(at: cursor + 32))
            let localOffset = Int(readUInt32LE(at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= count else { break }
            let nameData = data.subdata(in: nameStart..<nameEnd)
            let name = String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            let normalized = LocalBookImporter.normalizeZipPath(name)

            entriesByPath[normalized] = Entry(
                name: normalized,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            )
            cursor = nameEnd + extraLen + commentLen
        }
    }

    private func readEntryData(_ entry: Entry) -> Data? {
        let lh = entry.localHeaderOffset
        guard lh + 30 <= data.count, readUInt32LE(at: lh) == 0x04034b50 else { return nil }
        let nameLen = Int(readUInt16LE(at: lh + 26))
        let extraLen = Int(readUInt16LE(at: lh + 28))
        let payloadStart = lh + 30 + nameLen + extraLen
        let payloadEnd = payloadStart + entry.compressedSize
        guard payloadStart >= 0, payloadEnd <= data.count else { return nil }

        let compressed = data.subdata(in: payloadStart..<payloadEnd)
        if entry.compressionMethod == 0 {
            return compressed
        } else if entry.compressionMethod == 8 {
            return inflateRawDeflate(compressed, expectedSize: entry.uncompressedSize)
        }
        return nil
    }

    private func inflateRawDeflate(_ compressed: Data, expectedSize: Int) -> Data? {
        let initialCap = max(expectedSize, compressed.count * 4, 4096)
        var output = Data(count: initialCap)
        let decodedSize = compressed.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return output.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    initialCap,
                    srcBase,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        if decodedSize > 0 && decodedSize < initialCap {
            output.count = decodedSize
            return output
        }
        // Retry with larger buffer if output filled the buffer
        let largeCap = max(expectedSize * 2, compressed.count * 12, 512 * 1024)
        var largeOut = Data(count: largeCap)
        let retrySize = compressed.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return largeOut.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    largeCap,
                    srcBase,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard retrySize > 0 else { return nil }
        largeOut.count = retrySize
        return largeOut
    }

    private func readUInt16LE(at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

// MARK: - EPUB XML Parsers

private final class EPUBContainerParser: NSObject, XMLParserDelegate {
    private var rootPath: String?

    static func parseRootFilePath(from data: Data) -> String? {
        let delegate = EPUBContainerParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rootPath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName.lowercased().hasSuffix("rootfile"),
           let fullPath = attributeDict["full-path"], !fullPath.isEmpty {
            rootPath = fullPath
        }
    }
}

private final class EPUBOPFParser: NSObject, XMLParserDelegate {
    struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: String
    }

    var title: String?
    var author: String?
    var bookDescription: String?
    var coverMetaId: String?
    var manifest: [String: ManifestItem] = [:]
    var spineItemRefs: [String] = []

    private var currentElement = ""
    private var currentText = ""

    static func parse(data: Data) -> EPUBOPFParser {
        let delegate = EPUBOPFParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate
    }

    func resolvedCoverHref() -> String? {
        if let coverMetaId, let item = manifest[coverMetaId] {
            return item.href
        }
        if let navCover = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            return navCover.href
        }
        if let guessed = manifest.values.first(where: {
            $0.mediaType.hasPrefix("image/")
                && ($0.id.lowercased().contains("cover") || $0.href.lowercased().contains("cover"))
        }) {
            return guessed.href
        }
        return nil
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        currentElement = local
        currentText = ""

        switch local {
        case "meta":
            if attributeDict["name"]?.lowercased() == "cover",
               let content = attributeDict["content"], !content.isEmpty {
                coverMetaId = content
            }
        case "item":
            if let id = attributeDict["id"], let href = attributeDict["href"] {
                manifest[id] = ManifestItem(
                    id: id,
                    href: href,
                    mediaType: attributeDict["media-type"] ?? "",
                    properties: attributeDict["properties"] ?? ""
                )
            }
        case "itemref":
            if let idref = attributeDict["idref"], attributeDict["linear"]?.lowercased() != "no" {
                spineItemRefs.append(idref)
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch currentElement {
        case "title":
            if title == nil { title = trimmed }
        case "creator":
            if author == nil { author = trimmed }
        case "description":
            if bookDescription == nil { bookDescription = trimmed }
        default:
            break
        }
        currentElement = ""
        currentText = ""
    }
}

private final class EPUBNCXParser: NSObject, XMLParserDelegate {
    private let baseDir: String
    private var result: [String: String] = [:]
    private var inNavLabel = false
    private var inText = false
    private var currentTitle = ""
    private var pendingTitle: String?

    init(baseDir: String) {
        self.baseDir = baseDir
    }

    static func parse(data: Data, baseDir: String) -> [String: String] {
        let delegate = EPUBNCXParser(baseDir: baseDir)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "navlabel" {
            inNavLabel = true
        } else if local == "text" && inNavLabel {
            inText = true
            currentTitle = ""
        } else if local == "content", let src = attributeDict["src"], let title = pendingTitle {
            let cleanSrc = (src.components(separatedBy: "#").first ?? src).removingPercentEncoding ?? src
            let full = baseDir.isEmpty ? cleanSrc : "\(baseDir)/\(cleanSrc)"
            let normalized = LocalBookImporter.normalizeZipPath(full)
            if result[normalized] == nil {
                result[normalized] = title
            }
            pendingTitle = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { currentTitle.append(string) }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "text" && inText {
            let trimmed = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { pendingTitle = trimmed }
            inText = false
        } else if local == "navlabel" {
            inNavLabel = false
        }
    }
}

private final class EPUBNavParser: NSObject, XMLParserDelegate {
    private let baseDir: String
    private var result: [String: String] = [:]
    private var currentHref: String?
    private var currentTitle = ""

    init(baseDir: String) {
        self.baseDir = baseDir
    }

    static func parse(data: Data, baseDir: String) -> [String: String] {
        let delegate = EPUBNavParser(baseDir: baseDir)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "a", let href = attributeDict["href"], !href.isEmpty {
            currentHref = href
            currentTitle = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentHref != nil { currentTitle.append(string) }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "a", let href = currentHref {
            let title = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                let cleanHref = (href.components(separatedBy: "#").first ?? href).removingPercentEncoding ?? href
                let full = baseDir.isEmpty ? cleanHref : "\(baseDir)/\(cleanHref)"
                let normalized = LocalBookImporter.normalizeZipPath(full)
                if result[normalized] == nil {
                    result[normalized] = title
                }
            }
            currentHref = nil
            currentTitle = ""
        }
    }
}
