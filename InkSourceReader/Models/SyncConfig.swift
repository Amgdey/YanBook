import Foundation

enum KOSyncHashMode: String, Codable, CaseIterable, Identifiable {
    case partialMD5 = "partialMD5"
    case filenameMD5 = "filenameMD5"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .partialMD5: return "文件内容 MD5（KOReader 默认）"
        case .filenameMD5: return "文件名 MD5"
        }
    }

    var shortHint: String {
        switch self {
        case .partialMD5: return "对文件分段采样计算 MD5，两台设备使用同一份文件时最准确"
        case .filenameMD5: return "按文件名计算 MD5，适合 CrossLink 中选择了「按文件名匹配」时使用"
        }
    }
}

struct WebDAVConfig: Codable, Equatable, Sendable {
    var serverURL: String = "https://dav.jianguoyun.com/dav/"
    var username: String = ""
    var password: String = ""
    var remoteFolder: String = "/砚书"
    var enableProgressSync: Bool = true

    init(
        serverURL: String = "https://dav.jianguoyun.com/dav/",
        username: String = "",
        password: String = "",
        remoteFolder: String = "/砚书",
        enableProgressSync: Bool = true
    ) {
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.remoteFolder = remoteFolder
        self.enableProgressSync = enableProgressSync
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverURL = (try? c.decodeIfPresent(String.self, forKey: .serverURL)) ?? "https://dav.jianguoyun.com/dav/"
        username = (try? c.decodeIfPresent(String.self, forKey: .username)) ?? ""
        password = (try? c.decodeIfPresent(String.self, forKey: .password)) ?? ""
        remoteFolder = (try? c.decodeIfPresent(String.self, forKey: .remoteFolder)) ?? "/砚书"
        enableProgressSync = (try? c.decodeIfPresent(Bool.self, forKey: .enableProgressSync)) ?? true
    }

    var isConfigured: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var normalizedBaseURL: String {
        var base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    var normalizedRemoteFolder: String {
        var folder = remoteFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        if folder.isEmpty { return "" }
        if !folder.hasPrefix("/") { folder = "/" + folder }
        while folder.count > 1 && folder.hasSuffix("/") { folder.removeLast() }
        return folder == "/" ? "" : folder
    }
}

struct KOSyncConfig: Codable, Equatable, Sendable {
    var isEnabled: Bool = false
    var serverURL: String = "https://sync.crosspointreader.com"
    var username: String = ""
    var password: String = ""
    var deviceName: String = "YanBook-iPhone"
    var deviceId: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    var hashMode: KOSyncHashMode = .partialMD5
    var autoSyncOnOpenAndClose: Bool = true

    var isConfigured: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var normalizedServerURL: String {
        var s = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

struct SyncConfig: Codable, Equatable, Sendable {
    var webDAV: WebDAVConfig = WebDAVConfig()
    var koSync: KOSyncConfig = KOSyncConfig()
}
