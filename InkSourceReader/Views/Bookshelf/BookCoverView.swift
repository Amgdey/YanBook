import SwiftUI
import UIKit

/// Renders a local cached cover, a remote book/comic cover (with Referer & User-Agent support),
/// or a refined ink-and-paper typographic placeholder — always locked to a uniform 0.72 aspect ratio.
struct BookCoverView: View {
    let title: String
    let author: String
    let coverUrl: String?
    var referer: String? = nil
    var headers: [String: String]? = nil

    @State private var loadedImage: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(0.72, contentMode: .fit)
            .overlay {
                if let img = resolvedImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 4, x: 0, y: 2)
            .task(id: coverTaskID) {
                await fetchCoverIfNeeded()
            }
    }

    private var coverTaskID: String {
        "\(coverUrl ?? "")|\(referer ?? "")"
    }

    private var resolvedImage: UIImage? {
        if let loadedImage { return loadedImage }
        guard let coverUrl, !coverUrl.isEmpty else { return nil }
        return RemoteImageLoader.shared.cachedImage(for: coverUrl, thumbnail: true)
    }

    private func fetchCoverIfNeeded() async {
        guard let coverUrl, !coverUrl.isEmpty else {
            loadedImage = nil
            return
        }
        if let cached = RemoteImageLoader.shared.cachedImage(for: coverUrl, thumbnail: true) {
            loadedImage = cached
            return
        }
        loadedImage = nil
        let img = await RemoteImageLoader.shared.loadImage(
            urlString: coverUrl,
            referer: referer,
            extraHeaders: headers,
            thumbnail: true
        )
        guard !Task.isCancelled else { return }
        if let img {
            loadedImage = img
        }
    }

    private var placeholder: some View {
        let palette = Self.palette(for: title)
        return ZStack {
            LinearGradient(
                colors: [palette.0, palette.1],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack {
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 2)
                    .padding(.leading, 8)
                Spacer()
            }
            VStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 10)
                Text(author)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
            }
        }
    }

    private static func palette(for seed: String) -> (Color, Color) {
        let palettes: [(Color, Color)] = [
            (Color(red: 0.22, green: 0.34, blue: 0.45), Color(red: 0.13, green: 0.20, blue: 0.29)),
            (Color(red: 0.42, green: 0.28, blue: 0.22), Color(red: 0.26, green: 0.17, blue: 0.13)),
            (Color(red: 0.21, green: 0.39, blue: 0.32), Color(red: 0.12, green: 0.24, blue: 0.20)),
            (Color(red: 0.36, green: 0.26, blue: 0.42), Color(red: 0.22, green: 0.15, blue: 0.28)),
            (Color(red: 0.46, green: 0.34, blue: 0.18), Color(red: 0.29, green: 0.21, blue: 0.10))
        ]
        let index = Int(UInt(bitPattern: seed.hashValue) % UInt(palettes.count))
        return palettes[index]
    }
}
