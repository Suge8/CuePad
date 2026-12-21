#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CueStore
import WebKit

/// 网页要的系统界面：选文件（只 Mac 要接，iOS 的网页视图自己弹）、alert、confirm、prompt、开新窗口。WKWebView 没有 UI 代理时这些全不做：macOS 上文件框点了没反应，
/// alert 直接过去，confirm 当取消、prompt 当空，`window.open` 与 `target=_blank` 什么也不开。
extension LivePreview: WKUIDelegate {
    struct PageAsk: Identifiable {
        enum Kind { case alert, confirm, prompt }

        let id = UUID()
        let kind: Kind
        let origin: String
        let message: String
        var text: String
        fileprivate let reply: (String?) -> Void
    }

    func answer(_ id: PageAsk.ID, _ value: String?) {
        guard let index = asks.firstIndex(where: { $0.id == id }) else { return }
        asks.remove(at: index).reply(value)
    }

    #if os(macOS)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        if let files = agent.upload {
            agent.upload = nil
            return files
        }
        return await FilePicker.web(multiple: parameters.allowsMultipleSelection, folders: parameters.allowsDirectories)
    }
    #endif

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(.alert, message, from: frame)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(.confirm, message, from: frame) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask(.prompt, prompt, from: frame, text: defaultText ?? "")
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        if LiveAddress.isLocal(url) {
            webView.load(navigationAction.request)
        } else if !Self.openOutside(url) {
            #if os(macOS)
            record.note("network", "The page asked to open \(url.absoluteString) in a new window: only web addresses open from the preview (in the user’s browser), so it wasn’t opened")
            #endif
        }
        return nil
    }

    private func ask(_ kind: PageAsk.Kind, _ message: String, from frame: WKFrameInfo, text: String = "") async -> String? {
        let origin = frame.securityOrigin
        let shown = origin.host.isEmpty ? web.url.map(LiveAddress.shown) ?? "" : origin.host + (origin.port == 0 ? "" : ":\(origin.port)")
        #if os(macOS)
        let said = "\(kind.shown) “\(message)”"
        if agent.acting, panes == 0 {
            record.note("dialog", said + (kind == .alert ? ": nobody is watching this page, so it was dismissed with OK" : ": nobody is watching this page, so it was answered with Cancel"))
            return nil
        }
        record.note("dialog", said + ": waiting for the user to answer in the preview; until then the page can’t be read or clicked")
        #endif
        return await withCheckedContinuation { reply in
            asks.append(PageAsk(kind: kind, origin: shown, message: message, text: text) { reply.resume(returning: $0) })
        }
    }

    /// 交给系统打开的只有网页地址（进用户的浏览器）。别的协议系统照类型起程序：file:// 指着的 .app、.command，某个 App 认领的协议；
    /// 页面脚本不问就能跑（`live eval`、`live click`），那个程序可以是 Agent 自己做的。
    @discardableResult static func openOutside(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { return false }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
        return true
    }
}
