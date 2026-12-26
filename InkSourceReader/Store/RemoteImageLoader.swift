import Foundation
import ImageIO
import UIKit

/// Shared remote image loader with browser User-Agent, automatic Referer,
/// Legado `,{"headers":{...}}` URL suffix support, in-flight request deduplication,
/// memory-pressure eviction, and safe downsampling to prevent OOM crashes on huge comic strips.
final class RemoteImageLoader: @unchecked Sendable {
    static let shared = RemoteImageLoader()

    private let thumbCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 150
        c.totalCostLimit = 30 * 1024 * 1024
        return c
    }()

    private let fullCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 24
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = URLCache(memoryCapacity: 12 * 1024 * 1024, diskCapacity: 80 * 1024 * 1024)
        return URLSession(configuration: config)
    }()

    private static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clearMemoryCaches(includeThumbnails: true)
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Release heavy full-res comic images on background to avoid iOS Jetsam termination
            self?.clearMemoryCaches(includeThumbnails: false)
        }
    }

    func clearMemoryCaches(includeThumbnails: Bool) {
        fullCache.removeAllObjects()
        if includeThumbnails {
            thumbCache.removeAllObjects()
        }
    }

    func cachedImage(for urlString: String, thumbnail: Bool) -> UIImage? {
        let cache = thumbnail ? thumbCache : fullCache
        return cache.object(forKey: urlString as NSString)
    }

    func invalidate(urlString: String) {
        thumbCache.removeObject(forKey: urlString as NSString)
        fullCache.removeObject(forKey: urlString as NSString)
    }

    func loadImage(
        urlString: String,
        referer: String? = nil,
        extraHeaders: [String: String]? = nil,
        thumbnail: Bool = false
    ) async -> UIImage? {
        let cache = thumbnail ? thumbCache : fullCache
        if let cached = cache.object(forKey: urlString as NSString) {
            return cached
        }

        let flightKey = "\(thumbnail ? "T" : "F")::\(urlString)"
        let existingTask: Task<UIImage?, Never>? = lock.withLock { inFlight[flightKey] }
        if let existingTask {
            return await existingTask.value
        }

        let task = Task<UIImage?, Never>(priority: .userInitiated) { [weak self] in
            guard let self else { return nil }
            defer {
                self.lock.withLock {
                    _ = self.inFlight.removeValue(forKey: flightKey)
                }
            }
            return await self.performLoad(
                urlString: urlString,
                referer: referer,
                extraHeaders: extraHeaders,
                thumbnail: thumbnail
            )
        }

        lock.withLock {
            inFlight[flightKey] = task
        }
        return await task.value
    }

    private func performLoad(
        urlString: String,
        referer: String?,
        extraHeaders: [String: String]?,
        thumbnail: Bool
    ) async -> UIImage? {
        let cache = thumbnail ? thumbCache : fullCache

        // Handle sandbox-independent `localcover://` and relocated `file://.../Covers/...` URLs first
        if let localCoverURL = StorageManager.shared.resolveLocalCoverFileURL(from: urlString) {
            return await Task.detached(priority: .userInitiated) { [cache] () -> UIImage? in
                guard let data = try? Data(contentsOf: localCoverURL),
                      let img = Self.decodeSafeImage(data: data, thumbnail: thumbnail) else { return nil }
                let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
                cache.setObject(img, forKey: urlString as NSString, cost: cost)
                return img
            }.value
        }

        let parsed = Self.parseImageURLAndHeaders(urlString)
        guard let url = parsed.url else { return nil }

        // Handle any other local file URL directly
        if url.isFileURL {
            return await Task.detached(priority: .userInitiated) { [cache] () -> UIImage? in
                guard let data = try? Data(contentsOf: url),
                      let img = Self.decodeSafeImage(data: data, thumbnail: thumbnail) else { return nil }
                let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
                cache.setObject(img, forKey: urlString as NSString, cost: cost)
                return img
            }.value
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        if let extraHeaders {
            for (k, v) in extraHeaders {
                request.setValue(v, forHTTPHeaderField: k)
            }
        }
        for (k, v) in parsed.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let hasReferer = request.allHTTPHeaderFields?.keys.contains(where: { $0.caseInsensitiveCompare("Referer") == .orderedSame }) ?? false
        if !hasReferer {
            if let ref = referer?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
                let cleanRef = ref.components(separatedBy: "#").first ?? ref
                request.setValue(cleanRef, forHTTPHeaderField: "Referer")
            } else if let scheme = url.scheme, let host = url.host {
                request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
            }
        }

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            // Guard against corrupt/absurdly huge binary responses (>25 MB)
            guard !data.isEmpty, data.count <= 25 * 1024 * 1024 else { return nil }

            return await Task.detached(priority: .userInitiated) { [cache] () -> UIImage? in
                guard let img = Self.decodeSafeImage(data: data, thumbnail: thumbnail) else { return nil }
                let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
                cache.setObject(img, forKey: urlString as NSString, cost: cost)
                return img
            }.value
        } catch {
            return nil
        }
    }

    /// Decodes image data with safe memory bounds (thumbnails capped at 360px; full comic pages downsampled only if >12 MP).
    private static func decodeSafeImage(data: Data, thumbnail: Bool) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }

        if thumbnail {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 360
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
                return UIImage(cgImage: cg)
            }
            return UIImage(data: data)
        }

        // For full-resolution comic images, preserve sharpness for vertical strips while preventing 100MB+ OOM decodes
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int,
           w > 0, h > 0 {
            let totalPixels = w * h
            if totalPixels > 12_000_000 || max(w, h) > 6000 {
                let scale = sqrt(12_000_000.0 / Double(totalPixels))
                let maxDim = max(1200, Int(Double(max(w, h)) * min(1.0, scale)))
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxDim
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
                    return UIImage(cgImage: cg)
                }
            }
        }
        return UIImage(data: data)
    }

    /// Parses normal URLs, protocol-relative `//host/...` URLs, and Legado `url,{"headers":{...}}` strings.
    static func parseImageURLAndHeaders(_ raw: String) -> (url: URL?, headers: [String: String]) {
        var str = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !str.isEmpty else { return (nil, [:]) }

        var headers: [String: String] = [:]
        if let commaBrace = str.range(of: ",{"), str.hasSuffix("}") {
            let urlPart = String(str[..<commaBrace.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let jsonPart = String(str[str.index(after: commaBrace.lowerBound)...])
            if let data = jsonPart.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let hdrs = obj["headers"] as? [String: Any] {
                for (k, v) in hdrs {
                    headers[k] = "\(v)"
                }
            }
            str = urlPart
        }

        if str.hasPrefix("//") {
            str = "https:" + str
        }
        if let url = URL(string: str) {
            return (url, headers)
        }
        if let encoded = str.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: encoded) {
            return (url, headers)
        }
        return (nil, headers)
    }
}
