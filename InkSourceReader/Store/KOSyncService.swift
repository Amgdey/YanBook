import Foundation

struct KOSyncRemoteProgress: Sendable, Equatable {
    let document: String
    let progress: String
    let percentage: Double
    let device: String
    let deviceId: String
    let timestamp: TimeInterval
}

enum KOSyncError: LocalizedError {
    case invalidConfiguration
    case invalidURL
    case missingDocumentIdentifier
    case unauthorized
    case usernameAlreadyExists
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            return "请先在设置中填写 KOReader 云同步的服务器、用户名和密码"
        case .invalidURL:
            return "KOReader 同步服务器地址格式无效"
        case .missingDocumentIdentifier:
            return "该书尚未生成跨设备文档标识，请先通过坚果云同步或导入本地书籍"
        case .unauthorized:
            return "用户名或密码不正确（HTTP 401）"
        case .usernameAlreadyExists:
            return "该用户名已被注册，请直接验证登录或更换用户名"
        case .httpError(let code, let detail):
            return "同步请求失败（HTTP \(code)）：\(detail)"
        }
    }
}

/// Zero-dependency KOReader Progress Sync (KOSync) client compatible with
/// `https://sync.koreader.rocks`, `https://sync.crosspointreader.com`, and self-hosted KOSync servers.
/// Strictly event-driven (no background timers or polling) to minimize battery & radio usage.
actor KOSyncService {
    static let shared = KOSyncService()

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpAdditionalHeaders = [
            "Accept": "application/vnd.koreader.v1+json",
            "User-Agent": "YanBook-KOSync/1.0"
        ]
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - Auth & Registration

    func register(config: KOSyncConfig) async throws {
        guard config.isConfigured else { throw KOSyncError.invalidConfiguration }
        let url = try endpointURL(base: config.normalizedServerURL, path: "/users/create")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "username": config.username.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": LocalBookImporter.md5Hex(config.password)
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw KOSyncError.httpError(0, "无响应")
        }
        if (200...299).contains(http.statusCode) { return }
        if http.statusCode == 409 || http.statusCode == 402 {
            throw KOSyncError.usernameAlreadyExists
        }
        let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        throw KOSyncError.httpError(http.statusCode, msg)
    }

    func verifyAuth(config: KOSyncConfig) async throws {
        guard config.isConfigured else { throw KOSyncError.invalidConfiguration }
        let url = try endpointURL(base: config.normalizedServerURL, path: "/users/auth")
        let req = authorizedRequest(url: url, method: "GET", config: config)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw KOSyncError.httpError(0, "无响应")
        }
        if (200...299).contains(http.statusCode) { return }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw KOSyncError.unauthorized
        }
        let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        throw KOSyncError.httpError(http.statusCode, msg)
    }

    // MARK: - Push & Pull Reading Progress

    func pushProgress(
        document: String,
        progress: String,
        percentage: Double,
        config: KOSyncConfig
    ) async throws {
        guard config.isConfigured else { throw KOSyncError.invalidConfiguration }
        let url = try endpointURL(base: config.normalizedServerURL, path: "/syncs/progress")
        var req = authorizedRequest(url: url, method: "PUT", config: config)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let clampedPct = min(1.0, max(0.0, percentage))
        let payload: [String: Any] = [
            "document": document,
            "progress": progress,
            "percentage": clampedPct,
            "device": config.deviceName.isEmpty ? "YanBook-iPhone" : config.deviceName,
            "device_id": config.deviceId
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw KOSyncError.httpError(0, "无响应")
        }
        if (200...299).contains(http.statusCode) { return }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw KOSyncError.unauthorized
        }
        let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        throw KOSyncError.httpError(http.statusCode, msg)
    }

    func pullProgress(document: String, config: KOSyncConfig) async throws -> KOSyncRemoteProgress? {
        guard config.isConfigured else { throw KOSyncError.invalidConfiguration }
        let encodedDoc = document.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? document
        let url = try endpointURL(base: config.normalizedServerURL, path: "/syncs/progress/\(encodedDoc)")
        let req = authorizedRequest(url: url, method: "GET", config: config)

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw KOSyncError.httpError(0, "无响应")
        }
        if http.statusCode == 404 { return nil }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw KOSyncError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw KOSyncError.httpError(http.statusCode, msg)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let percentageVal = json["percentage"] as? Double ?? (json["percentage"] as? NSNumber)?.doubleValue else {
            return nil
        }

        let progressStr = (json["progress"] as? String) ?? ""
        let device = (json["device"] as? String) ?? "未知设备"
        let deviceId = (json["device_id"] as? String) ?? ""
        let timestamp = (json["timestamp"] as? Double)
            ?? (json["timestamp"] as? NSNumber)?.doubleValue
            ?? 0

        return KOSyncRemoteProgress(
            document: (json["document"] as? String) ?? document,
            progress: progressStr,
            percentage: min(1.0, max(0.0, percentageVal)),
            device: device,
            deviceId: deviceId,
            timestamp: timestamp
        )
    }

    // MARK: - Helpers

    private func endpointURL(base: String, path: String) throws -> URL {
        guard let url = URL(string: base + path) else {
            throw KOSyncError.invalidURL
        }
        return url
    }

    private func authorizedRequest(url: URL, method: String, config: KOSyncConfig) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(config.username.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-auth-user")
        req.setValue(LocalBookImporter.md5Hex(config.password), forHTTPHeaderField: "x-auth-key")
        return req
    }
}

// MARK: - Document ID & Percentage Position Mapper

enum KOSyncProgressMapper {
    static func documentIdentifier(for book: BookshelfBook, mode: KOSyncHashMode, storage: StorageManager = .shared) -> String? {
        let resolvedFileName = book.localFileName ?? "\(book.name).txt"
        switch mode {
        case .filenameMD5:
            return LocalBookImporter.md5Hex(resolvedFileName)
        case .partialMD5:
            if let existing = book.koSyncPartialMD5, !existing.isEmpty {
                return existing
            }
            if let origURL = storage.localBookOriginalURL(for: book.id, fileName: book.localFileName),
               let data = try? Data(contentsOf: origURL), !data.isEmpty {
                return LocalBookImporter.koreaderPartialMD5(of: data)
            }
            // Fallback to filename MD5 for unexported online books
            return LocalBookImporter.md5Hex(resolvedFileName)
        }
    }

    static func buildProgressToken(book: BookshelfBook, chapterIndex: Int, charOffset: Int) -> String {
        if book.chapterSpineIndices.indices.contains(chapterIndex) {
            let spine = book.chapterSpineIndices[chapterIndex]
            return "/body/DocFragment[\(spine)]/body/p[1]"
        }
        return "chapter:\(chapterIndex):\(charOffset)"
    }

    static func effectiveChapterByteCounts(for book: BookshelfBook, storage: StorageManager = .shared) -> [Int] {
        let totalChapters = book.chapters.count
        guard totalChapters > 0 else { return [] }
        if book.chapterCharCounts.count == totalChapters, book.chapterCharCounts.contains(where: { $0 > 0 }) {
            return book.chapterCharCounts
        }
        // Lazily compute UTF-8 byte lengths from cached chapters for books imported before this update
        var computed: [Int] = []
        computed.reserveCapacity(totalChapters)
        var hasAny = false
        for (idx, chapter) in book.chapters.enumerated() {
            if let text = storage.loadCachedChapter(bookId: book.id, chapterIndex: idx) {
                computed.append(max(1, chapter.title.utf8.count + text.utf8.count + 4))
                hasAny = true
            } else {
                computed.append(0)
            }
        }
        return hasAny ? computed : []
    }

    static func computePercentage(book: BookshelfBook, chapterIndex: Int, charOffset: Int, storage: StorageManager = .shared) -> Double {
        let totalChapters = book.chapters.count
        guard totalChapters > 0 else { return 0 }
        let safeChapter = min(max(0, chapterIndex), totalChapters - 1)

        let weights = effectiveChapterByteCounts(for: book, storage: storage)
        if weights.count == totalChapters {
            let totalBytes = weights.reduce(0, +)
            if totalBytes > 0 {
                let prefixBytes = weights.prefix(safeChapter).reduce(0, +)
                let currentLen = max(1, weights[safeChapter])
                // Approximate UTF-8 bytes from character offset (~3 bytes/CJK char)
                let approxByteOffset = min(currentLen, max(0, charOffset * 3))
                return min(1.0, max(0.0, Double(prefixBytes + approxByteOffset) / Double(totalBytes)))
            }
        }

        // Chapter-count fallback
        return min(1.0, max(0.0, Double(safeChapter) / Double(max(1, totalChapters))))
    }

    private static let docFragmentRegex = try? NSRegularExpression(
        pattern: "DocFragment\\[(\\d+)\\]",
        options: []
    )

    static func resolvePosition(
        remote: KOSyncRemoteProgress,
        for book: BookshelfBook,
        storage: StorageManager = .shared
    ) -> (chapterIndex: Int, charOffset: Int) {
        let totalChapters = book.chapters.count
        guard totalChapters > 0 else { return (0, 0) }

        // 1. For EPUBs, match KOReader/CrossPoint's exact `/body/DocFragment[N]` spine index first
        if !book.chapterSpineIndices.isEmpty,
           let regex = docFragmentRegex,
           let match = regex.firstMatch(in: remote.progress, range: NSRange(remote.progress.startIndex..<remote.progress.endIndex, in: remote.progress)),
           let numRange = Range(match.range(at: 1), in: remote.progress),
           let spineNum = Int(remote.progress[numRange]),
           let chapterIdx = book.chapterSpineIndices.firstIndex(of: spineNum) {
            return (chapterIdx, 0)
        }

        // 2. Match YanBook's own `chapter:<idx>:<offset>` token if present
        if remote.progress.hasPrefix("chapter:") {
            let parts = remote.progress.split(separator: ":")
            if parts.count >= 3, let idx = Int(parts[1]), let offset = Int(parts[2]), book.chapters.indices.contains(idx) {
                return (idx, max(0, offset))
            }
        }

        return resolvePosition(percentage: remote.percentage, for: book, storage: storage)
    }

    static func resolvePosition(percentage: Double, for book: BookshelfBook, storage: StorageManager = .shared) -> (chapterIndex: Int, charOffset: Int) {
        let totalChapters = book.chapters.count
        guard totalChapters > 0 else { return (0, 0) }
        let clamped = min(1.0, max(0.0, percentage))

        let weights = effectiveChapterByteCounts(for: book, storage: storage)
        if weights.count == totalChapters {
            let totalBytes = weights.reduce(0, +)
            if totalBytes > 0 {
                let targetByte = Int((Double(totalBytes) * clamped).rounded())
                var running = 0
                for (idx, count) in weights.enumerated() {
                    if targetByte < running + count || idx == totalChapters - 1 {
                        let byteOffset = max(0, targetByte - running)
                        let approxCharOffset = byteOffset / 3
                        return (idx, approxCharOffset)
                    }
                    running += count
                }
            }
        }

        let targetIndex = min(totalChapters - 1, max(0, Int((Double(totalChapters) * clamped).rounded(.down))))
        return (targetIndex, 0)
    }
}
