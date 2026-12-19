import SwiftUI
import UIKit

/// In-memory image cache for manga pages and extension covers.
private final class HeaderImageCache {
    static let shared = HeaderImageCache()
    let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        return c
    }()
}

/// Async image loader that sends custom HTTP headers (`Referer`, `User-Agent`),
/// required by many manga extension image CDNs where SwiftUI's `AsyncImage` fails.
struct HeaderAsyncImage: View {
    let url: URL?
    let headers: [String: String]
    var contentMode: ContentMode = .fit

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Button("Retry") {
                        failed = false
                        Task { await load() }
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
        }
        .task(id: url?.absoluteString) {
            await load()
        }
    }

    private func load() async {
        guard let url else {
            failed = true
            return
        }
        let cacheKey = url.absoluteString as NSString
        if let cached = HeaderImageCache.shared.cache.object(forKey: cacheKey) {
            image = cached
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failed = true
                return
            }
            if let decoded = UIImage(data: data) {
                HeaderImageCache.shared.cache.setObject(decoded, forKey: cacheKey)
                image = decoded
            } else {
                failed = true
            }
        } catch {
            failed = true
        }
    }
}
