import Foundation
import JavaScriptCore

/// HTTP client tailored for Chinese novel sites:
/// - Parses Legado `url,{"method":"POST","body":"...","charset":"GBK","headers":{...}}`
/// - Supports `@js:` / `<js>...</js>` dynamic searchUrl scripts
/// - Properly handles URL-encoded form bodies vs raw JSON bodies
/// - Supports GBK / GB18030 / Big5 / UTF-8 encoding & HTML `<meta charset>` detection
public final class SourceHTTPClient: @unchecked Sendable {
    public static let shared = SourceHTTPClient()

    private let session: URLSession
    public static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 25
            config.httpShouldSetCookies = true
            self.session = URLSession(configuration: config)
        }
    }

    public struct FetchResponse: Sendable {
        public let statusCode: Int
        public let requestURL: String
        public let finalURL: String
        public let body: String
    }

    public func fetch(
        urlRule: String,
        baseUrl: String,
        headers: [String: String] = [:],
        keyword: String? = nil,
        page: Int = 1,
        timeout: TimeInterval? = nil
    ) async throws -> FetchResponse {
        var (request, charset) = try buildRequest(
            urlRule: urlRule,
            baseUrl: baseUrl,
            sourceHeaders: headers,
            keyword: keyword,
            page: page
        )
        if let timeout {
            request.timeoutInterval = timeout
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw BookSourceError.networkFailure(error.localizedDescription)
        }

        // Prevent OOM if a broken source redirects to a huge binary/media file
        guard data.count <= 8 * 1024 * 1024 else {
            throw BookSourceError.parseFailure("响应体积过大（超过 8 MB），已跳过解析")
        }

        let httpResponse = response as? HTTPURLResponse
        let statusCode = httpResponse?.statusCode ?? 200
        let requestURL = request.url?.absoluteString ?? baseUrl
        let finalURL = response.url?.absoluteString ?? requestURL
        let contentType = httpResponse?.value(forHTTPHeaderField: "Content-Type")

        let decoded = Self.decodeText(data: data, preferredCharset: charset, contentType: contentType)
        return FetchResponse(statusCode: statusCode, requestURL: requestURL, finalURL: finalURL, body: decoded)
    }

    // MARK: - Legado URL & Request Builder

    public func buildRequest(
        urlRule: String,
        baseUrl: String,
        sourceHeaders: [String: String] = [:],
        keyword: String? = nil,
        page: Int = 1
    ) throws -> (URLRequest, String?) {
        let cleanBase = Self.stripFragment(from: baseUrl)
        var rawUrl = urlRule.trimmingCharacters(in: .whitespacesAndNewlines)

        // Evaluate optional @js: or <js>...</js> in searchUrl
        rawUrl = evaluateUrlJSIfNeeded(rawUrl, baseUrl: cleanBase, keyword: keyword ?? "", page: page)

        var options: [String: Any] = [:]

        // Split Legado `url, {json options}` (tolerates whitespace/newlines between `,` and `{`)
        if let (urlPart, optPart) = Self.splitUrlAndOptions(rawUrl) {
            rawUrl = urlPart
            if let data = optPart.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                options = parsed
            }
        }

        let charset = (options["charset"] as? String)?.uppercased()
        let rawKey = keyword ?? ""
        let encodedKey = Self.percentEncode(rawKey, charset: charset)

        // Replace placeholders in URL path/query (always percent-encoded)
        rawUrl = Self.replacePlaceholders(in: rawUrl, rawKey: rawKey, encodedKey: encodedKey, page: page, encodeKey: true)

        let resolvedUrlStr = RuleAnalyzer.resolveURL(rawUrl, baseUrl: cleanBase)
        guard let url = URL(string: resolvedUrlStr) else {
            throw BookSourceError.invalidURL(resolvedUrlStr)
        }

        var request = URLRequest(url: url)
        request.httpMethod = (options["method"] as? String)?.uppercased() ?? "GET"
        request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        if !cleanBase.isEmpty {
            request.setValue(cleanBase, forHTTPHeaderField: "Referer")
        }

        for (k, v) in sourceHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let optHeaders = options["headers"] as? [String: Any] {
            for (k, v) in optHeaders {
                request.setValue("\(v)", forHTTPHeaderField: k)
            }
        }

        if let bodyTemplate = options["body"] as? String {
            let trimmedTemplate = bodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            let isJSONBody = trimmedTemplate.hasPrefix("{") || trimmedTemplate.hasPrefix("[")
                || (request.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("json") == true)

            let bodyStr: String
            if isJSONBody {
                let jsonSafeKey = rawKey
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                bodyStr = Self.replacePlaceholders(in: bodyTemplate, rawKey: jsonSafeKey, encodedKey: encodedKey, page: page, encodeKey: false)
            } else {
                bodyStr = Self.replacePlaceholders(in: bodyTemplate, rawKey: rawKey, encodedKey: encodedKey, page: page, encodeKey: true)
            }

            if !isJSONBody, let enc = Self.stringEncoding(for: charset), let data = bodyStr.data(using: enc) {
                request.httpBody = data
            } else {
                request.httpBody = bodyStr.data(using: .utf8)
            }

            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                if isJSONBody {
                    request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                } else {
                    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                }
            }
        }

        return (request, charset)
    }

    private static func replacePlaceholders(
        in template: String,
        rawKey: String,
        encodedKey: String,
        page: Int,
        encodeKey: Bool
    ) -> String {
        let keyVal = encodeKey ? encodedKey : rawKey
        return template
            .replacingOccurrences(of: "{{encodeURI(key)}}", with: encodedKey)
            .replacingOccurrences(of: "{{key}}", with: keyVal)
            .replacingOccurrences(of: "{{searchKey}}", with: keyVal)
            .replacingOccurrences(of: "{{page}}", with: "\(page)")
    }

    private func evaluateUrlJSIfNeeded(_ raw: String, baseUrl: String, keyword: String, page: Int) -> String {
        let code: String
        let prefix: String
        if raw.hasPrefix("@js:") {
            prefix = ""
            code = String(raw.dropFirst(4))
        } else if let start = raw.range(of: "<js>"), let end = raw.range(of: "</js>") {
            prefix = String(raw[..<start.lowerBound])
            code = String(raw[start.upperBound..<end.lowerBound])
        } else {
            return raw
        }

        guard let js = JSContext() else { return raw }
        js.exceptionHandler = { _, _ in }
        js.setObject(keyword, forKeyedSubscript: "key" as NSString)
        js.setObject(page, forKeyedSubscript: "page" as NSString)
        js.setObject(baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        js.setObject(prefix, forKeyedSubscript: "result" as NSString)

        if let evaluated = js.evaluateScript(code)?.toString(),
           !evaluated.isEmpty, evaluated != "undefined", evaluated != "null" {
            return evaluated
        }
        return raw
    }

    private static func splitUrlAndOptions(_ raw: String) -> (String, String)? {
        guard let regex = try? NSRegularExpression(pattern: ",\\s*\\{"),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..<raw.endIndex, in: raw)),
              let range = Range(match.range, in: raw) else {
            return nil
        }
        let urlPart = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let braceIndex = raw.index(before: range.upperBound)
        let optPart = String(raw[braceIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (urlPart, optPart)
    }

    public static func stripFragment(from url: String) -> String {
        if let hash = url.firstIndex(of: "#") {
            return String(url[..<hash]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Encoding & Decoding (UTF-8 / GBK / GB18030 / Big5)

    public static func percentEncode(_ text: String, charset: String?) -> String {
        let encoding = stringEncoding(for: charset) ?? .utf8
        guard let data = text.data(using: encoding) else {
            return text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        }
        var out = ""
        for byte in data {
            if (byte >= 0x41 && byte <= 0x5A) ||
               (byte >= 0x61 && byte <= 0x7A) ||
               (byte >= 0x30 && byte <= 0x39) ||
               byte == 0x2D || byte == 0x5F || byte == 0x2E || byte == 0x7E {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    public static func decodeText(data: Data, preferredCharset: String?, contentType: String?) -> String {
        // 1. Explicit charset from book source
        if let enc = stringEncoding(for: preferredCharset), let str = String(data: data, encoding: enc) {
            return str
        }
        // 2. Charset from HTTP Content-Type header
        if let ct = contentType?.lowercased() {
            if ct.contains("gbk") || ct.contains("gb2312") || ct.contains("gb18030"),
               let enc = stringEncoding(for: "GB18030"),
               let str = String(data: data, encoding: enc) {
                return str
            }
            if ct.contains("big5"),
               let enc = stringEncoding(for: "BIG5"),
               let str = String(data: data, encoding: enc) {
                return str
            }
        }
        // 3. Sniff HTML `<meta charset="gbk">` in first 2KB
        let headData = data.prefix(2048)
        let asciiHead = String(decoding: headData, as: UTF8.self).lowercased()
        if (asciiHead.contains("charset=gbk") || asciiHead.contains("charset=\"gbk\"") ||
            asciiHead.contains("charset=gb2312") || asciiHead.contains("charset=\"gb2312\"") ||
            asciiHead.contains("charset=gb18030")),
           let enc = stringEncoding(for: "GB18030"),
           let str = String(data: data, encoding: enc) {
            return str
        }
        // 4. Valid UTF-8
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        // 5. Fallback to GB18030 (covers GBK and GB2312)
        if let gbk = stringEncoding(for: "GB18030"), let str = String(data: data, encoding: gbk) {
            return str
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func stringEncoding(for name: String?) -> String.Encoding? {
        guard let upper = name?.uppercased() else { return nil }
        if upper.contains("UTF-8") || upper == "UTF8" {
            return .utf8
        }
        if upper.contains("GBK") || upper.contains("GB2312") || upper.contains("GB18030") {
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
            return String.Encoding(rawValue: cfEnc)
        }
        if upper.contains("BIG5") {
            let cfEnc = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5.rawValue)
            )
            return String.Encoding(rawValue: cfEnc)
        }
        return nil
    }
}
