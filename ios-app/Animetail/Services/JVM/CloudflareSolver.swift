import Foundation
import Observation
import SwiftUI
import WebKit

/// Coordinates Cloudflare 403/503 challenge resolution and manual "Open in WebView"
/// sessions between the embedded JVM (`CloudflareBridge.nativeSolveChallenge`) and
/// SwiftUI's `WKWebView`.
@Observable
final class CloudflareSolver {
    static let shared = CloudflareSolver()

    static let userAgentDefaultsKey = "networkDefaultUserAgent"
    static let defaultUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    static var currentUserAgent: String {
        let saved = UserDefaults.standard.string(forKey: userAgentDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultUserAgent : saved
    }

    struct ChallengeRequest: Identifiable {
        let id = UUID()
        let url: URL
        let userAgent: String
        fileprivate let completionBox: CompletionBox
    }

    fileprivate final class CompletionBox: @unchecked Sendable {
        private let lock = NSLock()
        private let semaphore = DispatchSemaphore(value: 0)
        private var finished = false
        private var jsonResult: String = "{\"ok\":false,\"error\":\"cancelled\"}"

        func complete(json: String) {
            lock.lock()
            let shouldSignal = !finished
            if shouldSignal {
                finished = true
                jsonResult = json
            }
            lock.unlock()
            if shouldSignal {
                semaphore.signal()
            }
        }

        func wait(timeoutSeconds: TimeInterval) -> String {
            let result = semaphore.wait(timeout: .now() + timeoutSeconds)
            if result == .timedOut {
                complete(json: "{\"ok\":false,\"error\":\"Cloudflare WebView timed out\"}")
            }
            lock.lock()
            defer { lock.unlock() }
            return jsonResult
        }
    }

    @MainActor
    var activeRequest: ChallengeRequest?

    private init() {}

    /// Called on a background JVM/OkHttp thread via C callback (`anitail_cf_solver_fn`).
    /// Blocks until the user/WebView completes the challenge or cancels (max 120s).
    func solveBlocking(urlString: String, userAgent: String) -> String {
        guard let url = URL(string: urlString) else {
            return "{\"ok\":false,\"error\":\"Invalid URL\"}"
        }
        let effectiveUA = userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.currentUserAgent
            : userAgent

        AppLogger.shared.info("Opening WKWebView for Cloudflare challenge: \(url.absoluteString)", category: "Cloudflare")

        let box = CompletionBox()
        let request = ChallengeRequest(url: url, userAgent: effectiveUA, completionBox: box)

        DispatchQueue.main.async {
            self.activeRequest = request
        }

        let json = box.wait(timeoutSeconds: 120)

        DispatchQueue.main.async {
            if self.activeRequest?.id == request.id {
                self.activeRequest = nil
            }
        }

        return json
    }

    @MainActor
    func finishActiveRequest(
        request: ChallengeRequest,
        ok: Bool,
        userAgent: String,
        cookies: [[String: Any]],
        error: String? = nil
    ) {
        var payload: [String: Any] = [
            "ok": ok,
            "userAgent": userAgent,
            "cookies": cookies,
        ]
        if let error {
            payload["error"] = error
        }
        let json: String
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let str = String(data: data, encoding: .utf8)
        {
            json = str
        } else {
            json = "{\"ok\":false,\"error\":\"Serialization failed\"}"
        }
        request.completionBox.complete(json: json)
        if activeRequest?.id == request.id {
            activeRequest = nil
        }
    }

    @MainActor
    static func harvestCookies(for url: URL, from webView: WKWebView) async -> [[String: Any]] {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let allCookies = await store.allCookies()
        let host = (url.host ?? "").lowercased()

        var out: [[String: Any]] = []
        for cookie in allCookies {
            let domain = cookie.domain.lowercased()
            let stripped = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let matchesHost = host.isEmpty || host == stripped || host.hasSuffix(".\(stripped)")
            guard matchesHost else { continue }

            var dict: [String: Any] = [
                "name": cookie.name,
                "value": cookie.value,
                "domain": cookie.domain,
                "path": cookie.path,
                "secure": cookie.isSecure,
                "httpOnly": cookie.isHTTPOnly,
            ]
            if let exp = cookie.expiresDate {
                dict["expiresAt"] = Int64(exp.timeIntervalSince1970 * 1000.0)
            }
            out.append(dict)
        }
        return out
    }

    @MainActor
    static func clearAllWebViewCookies() async {
        let dataStore = WKWebsiteDataStore.default()
        let cookies = await dataStore.httpCookieStore.allCookies()
        for cookie in cookies {
            await dataStore.httpCookieStore.deleteCookie(cookie)
        }
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: types, modifiedSince: .distantPast)
        AppLogger.shared.info("Cleared \(cookies.count) WKWebView cookie(s) and website data", category: "Network")
    }
}

/// Reusable WKWebView sheet for both automatic Cloudflare challenges and manual "Open in WebView".
struct CloudflareWebViewSheet: View {
    let url: URL
    let userAgent: String
    let isAutomaticChallenge: Bool
    let title: String
    let onComplete: (_ ok: Bool, _ userAgent: String, _ cookies: [[String: Any]]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var webViewRef = WebViewHolder()
    @State private var pageTitle: String = ""
    @State private var statusText: String = "Loading…"
    @State private var isLoading: Bool = true
    @State private var didComplete: Bool = false

    final class WebViewHolder {
        weak var webView: WKWebView?
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isAutomaticChallenge {
                    HStack(spacing: 8) {
                        if isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "shield.lefthalf.filled")
                                .foregroundStyle(.orange)
                        }
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial)
                }

                CloudflareWKWebViewRepresentable(
                    url: url,
                    userAgent: userAgent,
                    holder: webViewRef,
                    onStateChange: { loading, title in
                        isLoading = loading
                        if !title.isEmpty { pageTitle = title }
                        if isAutomaticChallenge {
                            if loading {
                                statusText = "Loading Cloudflare check…"
                            } else {
                                statusText = "Complete any verification, or tap Done"
                                Task { await checkForCloudflareClearance() }
                            }
                        }
                    }
                )
            }
            .navigationTitle(pageTitle.isEmpty ? title : pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isAutomaticChallenge ? "Cancel" : "Close") {
                        finish(ok: !isAutomaticChallenge)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        finish(ok: true)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .onDisappear {
            if !didComplete {
                didComplete = true
                onComplete(false, userAgent, [])
            }
        }
    }

    @MainActor
    private func checkForCloudflareClearance() async {
        guard isAutomaticChallenge, !didComplete, let webView = webViewRef.webView else { return }
        let lowerTitle = (webView.title ?? "").lowercased()
        let isChallengeTitle =
            lowerTitle.contains("just a moment") ||
            lowerTitle.contains("attention required") ||
            lowerTitle.contains("checking your browser") ||
            lowerTitle.isEmpty
        if isChallengeTitle { return }

        let targetURL = webView.url ?? url
        let cookies = await CloudflareSolver.harvestCookies(for: targetURL, from: webView)
        let hasClearance = cookies.contains { ($0["name"] as? String) == "cf_clearance" }
        if hasClearance {
            statusText = "Cloudflare verified — returning cookies…"
            finish(ok: true)
        }
    }

    @MainActor
    private func finish(ok: Bool) {
        guard !didComplete else { return }
        didComplete = true
        Task {
            let cookies: [[String: Any]]
            let finalUA: String
            if ok, let webView = webViewRef.webView {
                let targetURL = webView.url ?? url
                cookies = await CloudflareSolver.harvestCookies(for: targetURL, from: webView)
                finalUA = webView.customUserAgent ?? userAgent
            } else {
                cookies = []
                finalUA = userAgent
            }
            onComplete(ok, finalUA, cookies)
            dismiss()
        }
    }
}

private struct CloudflareWKWebViewRepresentable: UIViewRepresentable {
    let url: URL
    let userAgent: String
    let holder: CloudflareWebViewSheet.WebViewHolder
    let onStateChange: (Bool, String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStateChange: onStateChange)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = userAgent
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        holder.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onStateChange: (Bool, String) -> Void

        init(onStateChange: @escaping (Bool, String) -> Void) {
            self.onStateChange = onStateChange
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onStateChange(true, webView.title ?? "")
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onStateChange(false, webView.title ?? "")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onStateChange(false, webView.title ?? "")
        }
    }
}
