import MonitorCore
import SwiftUI
import WebKit

/// 应用内的 Google 登录。会话只存在这个 app 自己的网页数据里，查询也由同一个会话发出，不取出 cookie。
@MainActor
final class GeminiWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let login = URL(string: "https://accounts.google.com/ServiceLogin?continue=https%3A%2F%2Fgemini.google.com%2Fusage")!
    private static let light = URL(string: "https://gemini.google.com/robots.txt")!
    private static let usage = URL(string: "https://gemini.google.com/usage")!

    /// 登录窗口当前所在的主机名，显示给用户核对。
    @Published private(set) var host = ""
    @Published private(set) var isLoading = false
    @Published private(set) var problem: String?
    /// 登录窗口走完了登录，到了 Gemini。
    var onSignedIn: (() -> Void)?

    private let store: WKWebsiteDataStore
    private var visible: WKWebView?
    private var hidden: WKWebView?
    private var loading: CheckedContinuation<Void, Error>?

    /// 预览和测试用不落盘的会话。
    init(persistent: Bool = true) {
        store = persistent ? WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6E1B0C52-3B0E-4E1C-9F0D-7B5C2A9D4F11")!) : .nonPersistent()
    }

    private func makeView() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 600), configuration: c)
        v.navigationDelegate = self
        v.uiDelegate = self
        return v
    }

    // MARK: 登录窗口

    func loginView() -> WKWebView {
        if let visible { return visible }
        let v = makeView()
        visible = v
        problem = nil
        v.load(URLRequest(url: Self.login))
        return v
    }

    func closeLogin() {
        visible?.stopLoading()
        visible = nil
        host = ""; problem = nil; isLoading = false
    }

    func reloadLogin() { problem = nil; visible?.load(URLRequest(url: Self.login)) }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame ?? true, let url = action.request.url, url.absoluteString != "about:blank" else { return decisionHandler(.allow) }
        if GeminiWebUsage.isGoogle(url) { return decisionHandler(.allow) }
        if webView === visible { problem = "已拦下前往 \(url.host ?? "其他网站") 的跳转，这里只允许 Google 的页面" }
        decisionHandler(.cancel)
    }

    /// 页面里的「了解详情」等新窗口链接，用默认浏览器打开。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if GeminiWebUsage.isGoogle(action.request.url), let url = action.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if webView === visible { isLoading = true; host = webView.url?.host ?? "" }
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === visible { host = webView.url?.host ?? "" }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === hidden { finish(nil); return }
        guard webView === visible else { return }
        isLoading = false
        // 登录页的下一站就是 Gemini，到了这里说明已登录。
        if webView.url?.host == "gemini.google.com" { onSignedIn?() }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(webView, error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(webView, error) }
    private func failed(_ webView: WKWebView, _ error: Error) {
        if webView === hidden { finish(error); return }
        let code = (error as NSError).code
        guard webView === visible, code != NSURLErrorCancelled, code != 102 else { return } // 102 是上面主动拦下的跳转
        isLoading = false
        problem = "页面打不开：\(error.localizedDescription)"
    }

    // MARK: 查询

    /// 在 gemini.google.com 自己的页面里发请求，脚本不会进入登录页。
    func read() async throws -> LimitReading {
        guard hidden == nil else { throw GeminiWebUsage.NotSignedIn() }
        let v = makeView()
        hidden = v
        defer { v.stopLoading(); hidden = nil }
        do {
            try await load(Self.light, in: v)
            return try await query(v)
        } catch is GeminiWebUsage.NotSignedIn {
            // 完整打开一次页面，让 Google 有机会更新会话，再试一次。
            try await load(Self.usage, in: v)
            guard v.url?.path.hasSuffix("/usage") == true else { throw GeminiWebUsage.NotSignedIn() }
            return try await query(v)
        }
    }

    private func query(_ v: WKWebView) async throws -> LimitReading {
        try await GeminiWebUsage.read { path, headers, form in
            guard v.url?.host == "gemini.google.com" else { throw GeminiWebUsage.NotSignedIn() }
            let script = """
            try {
              const r = await fetch(path, form === null ? {credentials: 'same-origin'} : {method: 'POST', headers, body: form, credentials: 'same-origin'});
              return {status: r.status, path: new URL(r.url).pathname, text: await r.text()};
            } catch (e) { return null; }
            """
            // 跳去登录页属于跨域，fetch 会失败，返回 nil。
            guard let o = try await v.callAsyncJavaScript(script, arguments: ["path": path, "headers": headers, "form": form ?? NSNull()], in: nil, contentWorld: .defaultClient) as? [String: Any],
                  let status = o["status"] as? Int, let text = o["text"] as? String, let at = o["path"] as? String else { throw GeminiWebUsage.NotSignedIn() }
            return .init(status: status, text: text, path: at)
        }
    }

    private func load(_ url: URL, in v: WKWebView) async throws {
        let timeout = Task { [weak self] in
            try await Task.sleep(nanoseconds: 25_000_000_000)
            self?.finish(URLError(.timedOut))
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loading = c
            v.load(URLRequest(url: url))
        }
    }
    private func finish(_ error: Error?) {
        guard let c = loading else { return }
        loading = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    /// 退出：删掉这个 app 里的全部 Google 会话数据，不影响浏览器。
    func clear() async {
        closeLogin()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

struct GeminiLoginView: NSViewRepresentable {
    let session: GeminiWebSession
    func makeNSView(context: Context) -> WKWebView { session.loginView() }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
