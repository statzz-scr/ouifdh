import Foundation
import WebKit
import SwiftUI
import Combine

final class SpatialWebViewModel: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView

    @Published var currentTitle: String = "Explore"
    @Published var isLoading: Bool = false
    /// Crisp snapshot mirrored to the right eye in stereo visor mode.
    @Published var mirroredFrame: UIImage?
    @Published var selectedTab: SpatialTab = .home

    enum SpatialTab: String, CaseIterable {
        case home
        case video
        case search

        var url: String {
            switch self {
            case .home: return "https://www.apple.com/apple-vision-pro/"
            case .video: return "https://www.youtube.com"
            case .search: return "https://duckduckgo.com"
            }
        }

        var systemImage: String {
            switch self {
            case .home: return "sparkles"
            case .video: return "play.rectangle.fill"
            case .search: return "magnifyingglass"
            }
        }
    }

    private var snapshotTimer: Timer?
    private var isCapturingSnapshot = false

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsAirPlayForMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView

        super.init()
        self.webView.navigationDelegate = self
        load(urlString: SpatialTab.video.url)
        startSnapshotMirror()
    }

    deinit {
        snapshotTimer?.invalidate()
    }

    func switchTab(_ tab: SpatialTab) {
        selectedTab = tab
        load(urlString: tab.url)
    }

    func load(urlString: String) {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !trimmed.contains("://") {
            if trimmed.contains(".") {
                trimmed = "https://" + trimmed
            } else {
                let query = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
                trimmed = "https://duckduckgo.com/?q=\(query)"
            }
        }
        guard let url = URL(string: trimmed) else { return }
        webView.load(URLRequest(url: url))
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func reload() {
        webView.reload()
    }

    // MARK: - Snapshot mirroring for stereo right eye

    private func startSnapshotMirror() {
        // ~12 fps lightweight snapshot keeps CPU/GPU cool while preserving 60 fps head tracking & passthrough.
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
            self?.captureSnapshotIfNeeded()
        }
    }

    private func captureSnapshotIfNeeded() {
        guard !isCapturingSnapshot, webView.bounds.width > 10, webView.bounds.height > 10 else { return }
        isCapturingSnapshot = true

        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        // Cap width for low latency while keeping text sharp inside the visor lens.
        config.snapshotWidth = NSNumber(value: Float(min(960, max(480, webView.bounds.width))))

        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self else { return }
            self.isCapturingSnapshot = false
            if let image {
                DispatchQueue.main.async {
                    self.mirroredFrame = image
                }
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        currentTitle = webView.title ?? "Browser"
        captureSnapshotIfNeeded()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }
}

struct SpatialWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // Persistent single WKWebView instance
    }
}
