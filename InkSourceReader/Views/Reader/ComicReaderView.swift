import SwiftUI
import UIKit

/// Seamless vertical waterfall reader for comic / image chapters (`bookSourceType == 2` or `<img>` chapters).
struct ComicReaderView: View {
    let chapterTitle: String
    let imageUrls: [String]
    let referer: String
    let headers: [String: String]?
    let theme: ReaderTheme
    let hasPreviousChapter: Bool
    let hasNextChapter: Bool
    let onToggleHUD: () -> Void
    let onPreviousChapter: () -> Void
    let onNextChapter: () -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                VStack(spacing: 4) {
                    Text(chapterTitle)
                        .font(.headline)
                        .foregroundStyle(theme.textColor)
                        .multilineTextAlignment(.center)
                    Text("共 \(imageUrls.count) 页")
                        .font(.caption)
                        .foregroundStyle(theme.textColor.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 56)
                .padding(.bottom, 16)
                .padding(.horizontal, 16)

                ForEach(Array(imageUrls.enumerated()), id: \.offset) { index, urlStr in
                    ComicPageImageRow(
                        index: index,
                        totalCount: imageUrls.count,
                        urlString: urlStr,
                        referer: referer,
                        headers: headers,
                        theme: theme
                    )
                    .onAppear {
                        preloadAhead(from: index)
                    }
                }

                HStack(spacing: 16) {
                    Button("上一话") { onPreviousChapter() }
                        .buttonStyle(.bordered)
                        .disabled(!hasPreviousChapter)
                    Button("下一话") { onNextChapter() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!hasNextChapter)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            }
        }
        .background(theme.backgroundColor.ignoresSafeArea())
        .contentShape(Rectangle())
        .onTapGesture {
            onToggleHUD()
        }
    }

    private func preloadAhead(from index: Int) {
        let nextIndices = [index + 1, index + 2].filter { imageUrls.indices.contains($0) }
        for idx in nextIndices {
            let url = imageUrls[idx]
            if RemoteImageLoader.shared.cachedImage(for: url, thumbnail: false) == nil {
                Task.detached(priority: .utility) {
                    _ = await RemoteImageLoader.shared.loadImage(
                        urlString: url,
                        referer: referer,
                        extraHeaders: headers,
                        thumbnail: false
                    )
                }
            }
        }
    }
}

private struct ComicPageImageRow: View {
    let index: Int
    let totalCount: Int
    let urlString: String
    let referer: String
    let headers: [String: String]?
    let theme: ReaderTheme

    @State private var image: UIImage?
    @State private var isLoading = true
    @State private var failed = false
    @State private var retryCount = 0

    var body: some View {
        Group {
            if let img = image ?? RemoteImageLoader.shared.cachedImage(for: urlString, thumbnail: false) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else if failed {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(theme.textColor.opacity(0.55))
                    Text("第 \(index + 1) / \(totalCount) 页加载失败")
                        .font(.caption)
                        .foregroundStyle(theme.textColor.opacity(0.7))
                    Button("点击重试") {
                        retryCount += 1
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 280)
                .background(theme.textColor.opacity(0.05))
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(theme.textColor)
                    Text("第 \(index + 1) / \(totalCount) 页")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(theme.textColor.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 320)
                .background(theme.textColor.opacity(0.04))
            }
        }
        .task(id: "\(urlString)#\(retryCount)") {
            await loadPageImage()
        }
    }

    private func loadPageImage() async {
        if let cached = RemoteImageLoader.shared.cachedImage(for: urlString, thumbnail: false) {
            image = cached
            isLoading = false
            failed = false
            return
        }
        isLoading = true
        failed = false
        let loaded = await RemoteImageLoader.shared.loadImage(
            urlString: urlString,
            referer: referer,
            extraHeaders: headers,
            thumbnail: false
        )
        guard !Task.isCancelled else { return }
        isLoading = false
        if let loaded {
            image = loaded
            failed = false
        } else {
            failed = true
        }
    }
}
