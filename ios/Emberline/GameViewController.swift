import UIKit
import WebKit

/// Hosts the EMBERLINE web bundle (staged into Emberline/web by `npm run build:ios`) inside a full-screen,
/// landscape-only WKWebView. The JavaScript bundle runs the full Three.js / WebGL2 game locally with no network.
final class GameViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private var webView: WKWebView!
    private let background = UIColor(red: 0.043, green: 0.055, blue: 0.078, alpha: 1.0)
    private let accent = UIColor(red: 1.0, green: 0.54, blue: 0.16, alpha: 1.0)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = background

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .default()
        // Audio starts only after the player taps "Start Game" (user gesture); nothing autoplays on launch.
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        // Disable text selection / long-press callouts inside the game canvas.
        let css = "html,body{-webkit-user-select:none;-webkit-touch-callout:none;-webkit-tap-highlight-color:transparent;overscroll-behavior:none;}"
        let escaped = css.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let source = "var st=document.createElement('style');st.textContent='\(escaped)';document.head&&document.head.appendChild(st);"
        let script = WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)

        let webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = background
        webView.scrollView.backgroundColor = background
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.minimumZoomScale = 1
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        if #available(iOS 16.4, *) {
            webView.isInspectable = false
        }
        view.addSubview(webView)
        self.webView = webView

        loadGame()
    }

    // MARK: - Loading

    private func loadGame() {
        guard let indexURL = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "web") else {
            showFatal(
                title: "Web bundle missing",
                message: "The folder Emberline/web was not found in this app bundle. Run `npm run build:ios` in the repository, regenerate the Xcode project with `xcodegen generate`, and rebuild the app."
            )
            return
        }
        webView.loadFileURL(indexURL, allowingReadAccessTo: indexURL.deletingLastPathComponent())
    }

    private func showFatal(title: String, message: String) {
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
        <style>html,body{margin:0;height:100%;background:#0b0e14;color:#f7ebd9;font-family:-apple-system,system-ui,sans-serif;}
        .wrap{height:100%;display:flex;flex-direction:column;justify-content:center;padding:0 28px;box-sizing:border-box;}
        h1{color:#ff8a2a;font-size:26px;letter-spacing:.08em;margin:0 0 8px;}p{font-size:15px;line-height:1.45;margin:0;color:#e6dccd;}</style>
        </head><body><div class="wrap"><h1>\(title)</h1><p>\(message)</p></div></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        // Everything is bundled: only local files (and about:blank) may load. External links would open in Safari.
        if url.isFileURL || url.scheme == "about" {
            decisionHandler(.allow)
        } else {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        // -999 (NSURLErrorCancelled) happens for normal redirects/reloads; ignore it.
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        showFatal(title: "EMBERLINE could not load", message: "\(error.localizedDescription) (\(ns.domain) \(ns.code))")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        showFatal(title: "EMBERLINE stopped loading", message: "\(error.localizedDescription) (\(ns.domain) \(ns.code))")
    }

    // MARK: - WKUIDelegate (JS dialogs are not used by the game; present them safely if they ever fire)

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: "EMBERLINE", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: "EMBERLINE", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    // MARK: - Presentation

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.bottom, .left, .right] }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeLeft }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
}
