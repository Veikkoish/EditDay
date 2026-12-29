import AppKit
import Darwin
import Foundation
import WebKit

/// An offscreen WKWebView that renders a motion page frame by frame on the virtual clock (ADR 0017).
///
/// - Window: borderless, never ordered front; activation policy `.prohibited` (no Dock icon, no focus change)
///   unless the host is a regular app (EditDay.app keeps `.regular`).
/// - Run loop: none of our own. `eday`'s async main runs the main CFRunLoop, and so does the test host.
/// - Size: the view is `width × density / scale` points with `pageZoom = density / scale`, so the CSS viewport is `width × height`
///   CSS px at `density` device px per CSS px, and the snapshot is exactly `width × density` by `height × density` pixels.
/// - Transparency: KVC `drawsBackground = false` (non-public, guarded; the public API alone renders opaque white).
/// - Isolation: file URL with read access to the page's folder only; every http(s)/ws(s)/ftp load is blocked by a
///   content rule list, and navigations away from file/about URLs are cancelled.
/// - Liveness: every WebKit step runs under `MainActorDeadline`; on timeout the WebContent process is killed.
@MainActor
final class WebFrameCapture: NSObject, WKNavigationDelegate {
    static let runLoopMechanism = "NSApplication.shared (.prohibited, never run) + Swift async-main CFRunLoop"
    static let ruleListID = "editday-motion-block-network-v2"
    /// Content-blocker regexes have no alternation, so one rule per scheme family.
    static let blockNetworkRules = "[" + ["^https?://", "^wss?://", "^ftp://"].map {
        #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"#
    }.joined(separator: ",") + "]"
    /// The selectors KVC uses for `drawsBackground` (there is no public setter).
    static let drawsBackgroundSelectors = ["setDrawsBackground:", "_setDrawsBackground:"]

    /// Only a host that is not a regular app (`eday`, tests) gives up its Dock icon; inside EditDay.app (`.regular`)
    /// the policy stays, or the app would lose its Dock icon and menu bar (D6). The `eday` inside EditDay.app counts as a
    /// regular app by its bundle, but is not one.
    nonisolated static func shouldProhibit(current: NSApplication.ActivationPolicy, process: String = ProcessInfo.processInfo.processName) -> Bool {
        current != .regular || process == "eday"
    }

    let width: Int
    let height: Int
    let method: TransparencyMethod
    let scale: CGFloat
    let frameTimeout: Duration
    let loadTimeout: Duration
    private let window: NSWindow
    private let webView: WKWebView
    private var navigation: CheckedContinuation<Void, any Error>?
    private(set) var terminated = false
    private var pid: Int32?
    private var blocksNetwork = false

    init(host: PageHost, method: TransparencyMethod, density: Int = 1, frameTimeout: Duration = .seconds(10),
         loadTimeout: Duration = .seconds(20)) throws(MotionError) {
        _ = NSApplication.shared
        if Self.shouldProhibit(current: NSApp.activationPolicy()) { NSApp.setActivationPolicy(.prohibited) }
        self.width = host.width * density
        self.height = host.height * density
        self.method = method
        self.frameTimeout = frameTimeout
        self.loadTimeout = loadTimeout
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 10, height: 10),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        let scale = max(window.backingScaleFactor, 1)
        self.scale = scale
        let points = NSSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        window.setContentSize(points)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        Self.addScripts(host, zoom: CGFloat(density) / scale, to: config.userContentController)
        let webView = WKWebView(frame: NSRect(origin: .zero, size: points), configuration: config)
        webView.pageZoom = CGFloat(density) / scale
        webView.underPageBackgroundColor = .clear
        if method != .publicAPI {
            guard Self.supportsDrawsBackground(webView) else {
                throw .unavailable("WKWebView no longer accepts drawsBackground; transparent pages are impossible "
                    + "(ADR 0017: use --method dual or the Core Animation fallback)")
            }
            webView.setValue(false, forKey: "drawsBackground")
        }
        self.window = window
        self.webView = webView
        super.init()
        webView.navigationDelegate = self
        window.contentView = webView
    }

    private static func addScripts(_ host: PageHost, zoom: CGFloat, to controller: WKUserContentController) {
        for source in [VirtualClockScript.host(host, zoom: zoom), VirtualClockScript.source] {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
    }

    /// What the next page loaded is told. Its size must be that of the view.
    func setHost(_ host: PageHost) {
        webView.configuration.userContentController.removeAllUserScripts()
        Self.addScripts(host, zoom: webView.pageZoom, to: webView.configuration.userContentController)
    }

    /// Runs a script that only looks at the page, after a `frame`.
    func measure(_ script: String) async throws(MotionError) -> Any? { try await call(script) }

    static func supportsDrawsBackground(_ webView: WKWebView) -> Bool {
        drawsBackgroundSelectors.contains { webView.responds(to: NSSelectorFromString($0)) }
    }

    /// The WebContent process id (private, guarded; used for the memory figure and for killing a hung page).
    var webProcessIdentifier: Int32? {
        if let pid { return pid }
        guard webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let id = (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, id > 0
        else { return nil }
        pid = id
        return id
    }

    /// Blocks network loads, loads `page` with read access to its own folder, awaits fonts, checks `window.ed`.
    func load(_ page: URL) async throws(MotionError) {
        try await MainActorDeadline.run(loadTimeout, frame: -1, onTimeout: { [weak self] in self?.killWebContent() }) {
            [self] () throws(MotionError) in
            try await installNetworkBlock()
            do {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                    navigation = c
                    webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
                }
            } catch {
                throw .page("load failed: \(error.localizedDescription)")
            }
            _ = webProcessIdentifier
            let ok = try await call("const r = await window.__edReady(); return r.ed === true;")
            guard ok as? Bool == true else { throw .page("the page does not define window.ed.render(t)") }
        }
    }

    /// Advances the virtual clock to `t`, renders, snapshots. Dual method: two snapshots over black and white.
    func frame(_ n: Int, at t: Double) async throws(MotionError) -> FrameImages {
        guard !terminated else { throw .page("WebContent process terminated") }
        return try await MainActorDeadline.run(frameTimeout, frame: n,
                                               onTimeout: { [weak self] in self?.killWebContent() }) {
            [self] () throws(MotionError) -> FrameImages in
            _ = try await call("await window.__edFrame(t); return true;", ["t": t])
            if method != .dual { return FrameImages(primary: try await snapshot(), overWhite: nil) }
            _ = try await call("return window.__edBackground('#000000')")
            let black = try await snapshot()
            _ = try await call("return window.__edBackground('#ffffff')")
            let white = try await snapshot()
            _ = try await call("return window.__edBackground('')")
            return FrameImages(primary: black, overWhite: white)
        }
    }

    func close() {
        resumeNavigation(MotionError.cancelled)
        webView.navigationDelegate = nil
        webView.stopLoading()
        window.contentView = nil
        window.close()
    }

    /// SIGKILLs our WebContent process (hung page); WebKit then fails every pending completion.
    func killWebContent() {
        terminated = true
        if let pid = webProcessIdentifier { kill(pid, SIGKILL) }
    }

    private func installNetworkBlock() async throws(MotionError) {
        guard !blocksNetwork else { return }
        guard let store = WKContentRuleListStore.default() else { throw .unavailable("no content rule list store") }
        do {
            let list = try await store.compileContentRuleList(forIdentifier: Self.ruleListID,
                                                              encodedContentRuleList: Self.blockNetworkRules)
            guard let list else { throw MotionError.unavailable("content rule list did not compile") }
            webView.configuration.userContentController.add(list)
            blocksNetwork = true
        } catch let error as MotionError {
            throw error
        } catch {
            throw .unavailable("content rule list: \(error.localizedDescription)")
        }
    }

    private func snapshot() async throws(MotionError) -> CGImage {
        let config = WKSnapshotConfiguration()
        let rect = NSRect(x: 0, y: 0, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        config.rect = rect
        config.snapshotWidth = NSNumber(value: Double(rect.width))
        config.afterScreenUpdates = false
        let image: NSImage
        do {
            image = try await webView.takeSnapshot(configuration: config)
        } catch {
            throw .page("snapshot failed: \(error.localizedDescription)")
        }
        var proposed = rect
        guard let cg = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            throw .page("snapshot has no CGImage")
        }
        return cg
    }

    private func call(_ body: String, _ arguments: [String: Any] = [:]) async throws(MotionError) -> Any? {
        do {
            return try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
        } catch {
            throw .page(terminated ? "WebContent process terminated" : "script failed: \(error.localizedDescription)")
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction)
        async -> WKNavigationActionPolicy
    {
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        return scheme == "file" || scheme == "about" ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { resumeNavigation(nil) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        resumeNavigation(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: any Error) {
        resumeNavigation(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        terminated = true
        resumeNavigation(MotionError.page("WebContent process terminated"))
    }

    private func resumeNavigation(_ error: (any Error)?) {
        guard let c = navigation else { return }
        navigation = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}

/// One captured frame: the snapshot, plus the over-white snapshot for the dual-background method.
struct FrameImages: Sendable {
    let primary: CGImage
    let overWhite: CGImage?
}
