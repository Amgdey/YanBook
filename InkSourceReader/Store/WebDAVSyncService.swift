import Foundation

struct WebDAVRemoteItem: Identifiable, Hashable, Sendable {
    var id: String { remotePath }
    let name: String
    let remotePath: String
    let isDirectory: Bool
    let contentLength: Int64
    let lastModified: String?

    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }

    var isSupportedBook: Bool {
        !isDirectory && (fileExtension == "txt" || fileExtension == "epub")
    }
}

enum WebDAVError: LocalizedError {
    case invalidConfiguration
    case invalidURL
    case httpError(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            return "请先在设置中填写坚果云 WebDAV 账号和应用密码"
        case .invalidURL:
            return "WebDAV 地址格式不正确"
        case .httpError(let code, let detail):
            if code == 401 || code == 403 {
                return "WebDAV 鉴权失败（\(code)），请确认使用的是坚果云「应用密码」而非登录密码"
            }
            if code == 404 {
                return "远端目录或文件不存在（404）"
            }
            return "WebDAV 请求失败（HTTP \(code)）：\(detail)"
        case .emptyResponse:
            return "WebDAV 服务器返回空响应"
        }
    }
}

/// Zero-dependency, strictly on-demand WebDAV client for Jianguoyun / standard WebDAV servers.
/// Uses an ephemeral URLSession with no background polling to keep battery usage minimal.
actor WebDAVSyncService {
    static let shared = WebDAVSyncService()

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 120
        cfg.httpAdditionalHeaders = ["User-Agent": "YanBook-WebDAV/1.0"]
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - Connection Test & Folder Creation

    func testConnection(config: WebDAVConfig) async throws -> String {
        guard config.isConfigured else { throw WebDAVError.invalidConfiguration }
        let folder = config.normalizedRemoteFolder
        let url = try buildURL(config: config, relativePath: folder, trailingSlash: true)

        var req = authorizedRequest(url: url, method: "PROPFIND", config: config)
        req.setValue("0", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw WebDAVError.emptyResponse }

        if http.statusCode == 207 || http.statusCode == 200 {
            return "连接成功，同步目录「\(folder.isEmpty ? "/" : folder)」已就绪"
        }
        if http.statusCode == 404 && !folder.isEmpty {
            try await ensureFolderExists(folderPath: folder, config: config)
            return "连接成功，已自动创建目录「\(folder)」"
        }
        throw WebDAVError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
    }

    func ensureFolderExists(folderPath: String, config: WebDAVConfig) async throws {
        let segments = folderPath.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return }

        var running = ""
        for seg in segments {
            running += "/\(seg)"
            let url = try buildURL(config: config, relativePath: running, trailingSlash: true)
            let req = authorizedRequest(url: url, method: "MKCOL", config: config)
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { continue }
            // 201 Created, 405 Method Not Allowed (already exists), 301/200 OK
            if !(200...299).contains(http.statusCode) && http.statusCode != 405 && http.statusCode != 301 {
                throw WebDAVError.httpError(http.statusCode, "创建目录 \(running) 失败")
            }
        }
    }

    // MARK: - List Remote Books & Subfolders

    func listItems(config: WebDAVConfig, folderPath: String? = nil) async throws -> [WebDAVRemoteItem] {
        guard config.isConfigured else { throw WebDAVError.invalidConfiguration }
        let targetFolder = folderPath ?? config.normalizedRemoteFolder
        let url = try buildURL(config: config, relativePath: targetFolder, trailingSlash: true)

        var req = authorizedRequest(url: url, method: "PROPFIND", config: config)
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:displayname/>
            <d:getcontentlength/>
            <d:getlastmodified/>
            <d:resourcetype/>
          </d:prop>
        </d:propfind>
        """.data(using: .utf8)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw WebDAVError.emptyResponse }

        if http.statusCode == 404 && !targetFolder.isEmpty {
            try await ensureFolderExists(folderPath: targetFolder, config: config)
            return []
        }
        guard http.statusCode == 207 || (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }

        let basePathPrefix = URL(string: config.normalizedBaseURL)?.path ?? ""
        let normalizedSelf = normalizePath(basePathPrefix + targetFolder)
        let parsed = WebDAVPropfindParser.parse(data: data, basePathPrefix: basePathPrefix)

        return parsed
            .filter { item in
                let itemFull = normalizePath(basePathPrefix + item.remotePath)
                if itemFull == normalizedSelf { return false }
                return item.isDirectory || item.isSupportedBook
            }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    // MARK: - Download / Upload

    func downloadFile(remotePath: String, config: WebDAVConfig) async throws -> Data {
        guard config.isConfigured else { throw WebDAVError.invalidConfiguration }
        let url = try buildURL(config: config, relativePath: remotePath, trailingSlash: false)
        let req = authorizedRequest(url: url, method: "GET", config: config)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw WebDAVError.emptyResponse }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }

    func uploadFile(data: Data, fileName: String, config: WebDAVConfig) async throws -> String {
        guard config.isConfigured else { throw WebDAVError.invalidConfiguration }
        let folder = config.normalizedRemoteFolder
        if !folder.isEmpty {
            try? await ensureFolderExists(folderPath: folder, config: config)
        }

        let cleanName = (fileName as NSString).lastPathComponent
        let remotePath = folder.isEmpty ? "/\(cleanName)" : "\(folder)/\(cleanName)"
        let url = try buildURL(config: config, relativePath: remotePath, trailingSlash: false)

        var req = authorizedRequest(url: url, method: "PUT", config: config)
        let mime = cleanName.lowercased().hasSuffix(".epub")
            ? "application/epub+zip"
            : "text/plain; charset=utf-8"
        req.setValue(mime, forHTTPHeaderField: "Content-Type")
        req.httpBody = data

        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw WebDAVError.emptyResponse }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return remotePath
    }

    // MARK: - Jianguoyun WebDAV `bookProgress` Chapter-Level Sync

    struct BookProgressRecord: Codable, Sendable, Equatable {
        let name: String
        let author: String
        let durChapterIndex: Int
        let durChapterTitle: String
        let durChapterPos: Int
        let durChapterTime: Int64

        init(
            name: String,
            author: String,
            durChapterIndex: Int,
            durChapterTitle: String,
            durChapterPos: Int,
            durChapterTime: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
        ) {
            self.name = name
            self.author = author
            self.durChapterIndex = durChapterIndex
            self.durChapterTitle = durChapterTitle
            self.durChapterPos = durChapterPos
            self.durChapterTime = durChapterTime
        }
    }

    func pushBookProgress(_ record: BookProgressRecord, config: WebDAVConfig) async throws {
        guard config.isConfigured else { throw WebDAVError.invalidConfiguration }
        let baseFolder = config.normalizedRemoteFolder
        let progressFolder = baseFolder.isEmpty ? "/bookProgress" : "\(baseFolder)/bookProgress"
        try? await ensureFolderExists(folderPath: progressFolder, config: config)

        let fileName = Self.progressFileName(name: record.name, author: record.author)
        let remotePath = "\(progressFolder)/\(fileName)"
        let url = try buildURL(config: config, relativePath: remotePath, trailingSlash: false)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let payload = try encoder.encode(record)

        var req = authorizedRequest(url: url, method: "PUT", config: config)
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload

        let (_, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw WebDAVError.emptyResponse }
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVError.httpError(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
    }

    func pullBookProgress(bookName: String, author: String, config: WebDAVConfig) async throws -> BookProgressRecord? {
        guard config.isConfigured else { throw WebDAVError.invalidConfiguration }
        let baseFolder = config.normalizedRemoteFolder
        let candidateFolders: [String] = {
            var folders: [String] = []
            let primary = baseFolder.isEmpty ? "/bookProgress" : "\(baseFolder)/bookProgress"
            folders.append(primary)
            if !folders.contains("/bookProgress") { folders.append("/bookProgress") }
            if !folders.contains("/legado/bookProgress") { folders.append("/legado/bookProgress") }
            return folders
        }()

        let cleanName = Self.sanitizeFileComponent(bookName)
        let exactFileName = Self.progressFileName(name: bookName, author: author)
        let nameOnlyFileName = "\(cleanName).json"

        var candidatePaths: [String] = []
        for folder in candidateFolders {
            candidatePaths.append("\(folder)/\(exactFileName)")
            if nameOnlyFileName != exactFileName {
                candidatePaths.append("\(folder)/\(nameOnlyFileName)")
            }
        }

        // 1. Direct lookup for `<name>_<author>.json` and `<name>.json`
        for path in candidatePaths {
            if let record = try? await fetchProgressJSON(at: path, config: config) {
                return record
            }
        }

        // 2. Fallback: list `bookProgress/` for any `<name>_*.json` (in case author differs e.g. "本地导入" vs real author)
        for folder in candidateFolders {
            if let files = try? await listRawFiles(config: config, folderPath: folder),
               let matched = files.first(where: {
                   let lower = $0.name.lowercased()
                   return lower.hasSuffix(".json") && (
                       lower == "\(cleanName.lowercased()).json" ||
                       lower.hasPrefix("\(cleanName.lowercased())_")
                   )
               }),
               let record = try? await fetchProgressJSON(at: matched.remotePath, config: config) {
                return record
            }
        }

        return nil
    }

    private func fetchProgressJSON(at remotePath: String, config: WebDAVConfig) async throws -> BookProgressRecord? {
        let url = try buildURL(config: config, relativePath: remotePath, trailingSlash: false)
        let req = authorizedRequest(url: url, method: "GET", config: config)
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
            return nil
        }
        return try? JSONDecoder().decode(BookProgressRecord.self, from: data)
    }

    private func listRawFiles(config: WebDAVConfig, folderPath: String) async throws -> [WebDAVRemoteItem] {
        let url = try buildURL(config: config, relativePath: folderPath, trailingSlash: true)
        var req = authorizedRequest(url: url, method: "PROPFIND", config: config)
        req.setValue("1", forHTTPHeaderField: "Depth")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 207 || (200...299).contains(http.statusCode) else {
            return []
        }
        let basePathPrefix = URL(string: config.normalizedBaseURL)?.path ?? ""
        return WebDAVPropfindParser.parse(data: data, basePathPrefix: basePathPrefix).filter { !$0.isDirectory }
    }

    static func progressFileName(name: String, author: String) -> String {
        let safeName = sanitizeFileComponent(name)
        let safeAuthor = sanitizeFileComponent(author)
        if safeAuthor.isEmpty || safeAuthor == "本地导入" || safeAuthor == "未知作者" {
            return "\(safeName)_.json"
        }
        return "\(safeName)_\(safeAuthor).json"
    }

    private static func sanitizeFileComponent(_ text: String) -> String {
        text.replacingOccurrences(of: "/", with: "")
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolves a remote chapter title + index + charPos to the exact chapter index on this device,
    /// matching by normalized chapter title first so different screen sizes or cover pages never drift.
    static func resolveChapterPosition(
        for record: BookProgressRecord,
        in book: BookshelfBook
    ) -> (chapterIndex: Int, charOffset: Int) {
        let chapters = book.chapters
        guard !chapters.isEmpty else { return (0, 0) }

        let targetTitle = normalizeChapterTitle(record.durChapterTitle)
        if !targetTitle.isEmpty {
            // 1. Exact normalized title match
            if let exactIdx = chapters.firstIndex(where: { normalizeChapterTitle($0.title) == targetTitle }) {
                return (exactIdx, max(0, record.durChapterPos))
            }
            // 2. Containment match (handles minor prefix/suffix differences)
            if targetTitle.count >= 3,
               let partialIdx = chapters.firstIndex(where: {
                   let norm = normalizeChapterTitle($0.title)
                   return norm.contains(targetTitle) || targetTitle.contains(norm)
               }) {
                return (partialIdx, max(0, record.durChapterPos))
            }
        }

        // 3. Fallback to chapter index
        let clampedIdx = min(max(0, record.durChapterIndex), chapters.count - 1)
        return (clampedIdx, max(0, record.durChapterPos))
    }

    private static func normalizeChapterTitle(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "　", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "：", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Helpers

    private func authorizedRequest(url: URL, method: String, config: WebDAVConfig) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        let rawCred = "\(config.username.trimmingCharacters(in: .whitespacesAndNewlines)):\(config.password)"
        if let credData = rawCred.data(using: .utf8) {
            req.setValue("Basic \(credData.base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func buildURL(config: WebDAVConfig, relativePath: String, trailingSlash: Bool) throws -> URL {
        let base = config.normalizedBaseURL
        let encodedSegments = relativePath
            .split(separator: "/")
            .map { seg -> String in
                let raw = String(seg)
                return raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
            }
        var full = base
        if !encodedSegments.isEmpty {
            full += "/" + encodedSegments.joined(separator: "/")
        }
        if trailingSlash && !full.hasSuffix("/") {
            full += "/"
        }
        guard let url = URL(string: full) else {
            throw WebDAVError.invalidURL
        }
        return url
    }

    private func normalizePath(_ path: String) -> String {
        var p = path.removingPercentEncoding ?? path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

// MARK: - WebDAV PROPFIND XML Parser

private final class WebDAVPropfindParser: NSObject, XMLParserDelegate {
    private let basePathPrefix: String
    private var items: [WebDAVRemoteItem] = []

    private var inResponse = false
    private var currentElement = ""
    private var currentText = ""

    private var href = ""
    private var displayName = ""
    private var contentLength: Int64 = 0
    private var lastModified: String?
    private var isCollection = false

    init(basePathPrefix: String) {
        self.basePathPrefix = basePathPrefix
    }

    static func parse(data: Data, basePathPrefix: String) -> [WebDAVRemoteItem] {
        let delegate = WebDAVPropfindParser(basePathPrefix: basePathPrefix)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.items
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

        if local == "response" {
            inResponse = true
            href = ""
            displayName = ""
            contentLength = 0
            lastModified = nil
            isCollection = false
        } else if local == "collection" && inResponse {
            isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inResponse { currentText.append(string) }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        guard inResponse else { return }

        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local {
        case "href":
            href = trimmed
        case "displayname":
            displayName = trimmed
        case "getcontentlength":
            contentLength = Int64(trimmed) ?? 0
        case "getlastmodified":
            if !trimmed.isEmpty { lastModified = trimmed }
        case "response":
            finalizeResponse()
            inResponse = false
        default:
            break
        }
        currentElement = ""
        currentText = ""
    }

    private func finalizeResponse() {
        guard !href.isEmpty else { return }
        let rawPath: String
        if let parsedURL = URL(string: href) {
            rawPath = parsedURL.path
        } else {
            rawPath = href
        }
        var decodedPath = rawPath.removingPercentEncoding ?? rawPath
        let cleanPrefix = basePathPrefix.hasSuffix("/") ? String(basePathPrefix.dropLast()) : basePathPrefix
        if !cleanPrefix.isEmpty && decodedPath.hasPrefix(cleanPrefix) {
            decodedPath = String(decodedPath.dropFirst(cleanPrefix.count))
        }
        while decodedPath.count > 1 && decodedPath.hasSuffix("/") {
            decodedPath.removeLast()
        }
        if decodedPath.isEmpty { decodedPath = "/" }

        let name = displayName.isEmpty
            ? (decodedPath as NSString).lastPathComponent
            : displayName
        guard !name.isEmpty, name != "/" else { return }

        items.append(WebDAVRemoteItem(
            name: name,
            remotePath: decodedPath,
            isDirectory: isCollection,
            contentLength: contentLength,
            lastModified: lastModified
        ))
    }
}
