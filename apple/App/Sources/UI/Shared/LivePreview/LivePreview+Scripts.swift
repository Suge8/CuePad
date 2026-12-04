import Foundation
import WebKit

extension LivePreview {
    static let groundScript = """
        const solid = element => {
            const color = element && getComputedStyle(element).backgroundColor;
            return color && !/^(transparent|rgba\\(.*,\\s*0\\))$/.test(color) ? color : null;
        };
        const canvas = () => {
            const probe = document.createElement("div");
            probe.style.background = "Canvas";
            document.documentElement.append(probe);
            const color = getComputedStyle(probe).backgroundColor;
            probe.remove();
            return color;
        };
        return solid(document.documentElement) ?? solid(document.body) ?? canvas();
        """

    /// 底色由页面自己在可能变了时报（载入、样式表与 html、body 的属性变化、构造样式表、深浅色切换），App 不定时去网页里跑脚本：
    /// 从外面每跑一次脚本，WebKit 都起一阵 120Hz 的显示刷新，每秒一次就是每分钟近万次唤醒。
    /// 用页面的世界：构造样式表（`adoptedStyleSheets`、`CSSStyleSheet.replace`、`insertRule`）的改动没有 DOM 事件，只能换掉页面自己的原型方法来知道。
    static let groundWatch = """
        (() => {
            const ground = () => { \(groundScript) };
            let last = null, pending = false;
            const report = () => {
                pending = false;
                const color = ground();
                if (color === last) return;
                last = color;
                webkit.messageHandlers.\(GroundChannel.name).postMessage(color);
            };
            const soon = () => { if (!pending && document.documentElement) { pending = true; queueMicrotask(report); } };
            const styling = node => node && ["STYLE", "LINK", "HEAD", "BODY"].includes(node.nodeName);
            const root = node => node === document.documentElement || node === document.body;
            new MutationObserver(records => {
                if (records.some(r => r.type === "attributes" ? root(r.target) || styling(r.target)
                    : r.type === "characterData" ? styling(r.target.parentNode)
                    : styling(r.target) || [...r.addedNodes, ...r.removedNodes].some(styling))) soon();
            }).observe(document, { subtree: true, childList: true, characterData: true, attributes: true });
            document.addEventListener("load", e => { if (e.target.nodeName === "LINK") soon(); }, true);
            for (const type of ["transitionend", "animationend"]) document.addEventListener(type, e => { if (root(e.target)) soon(); }, true);
            addEventListener("DOMContentLoaded", soon);
            addEventListener("load", soon);
            matchMedia("(prefers-color-scheme: dark)").addEventListener("change", soon);
            const adopted = Object.getOwnPropertyDescriptor(Document.prototype, "adoptedStyleSheets");
            if (adopted?.set) Object.defineProperty(Document.prototype, "adoptedStyleSheets", { ...adopted, set(sheets) { adopted.set.call(this, sheets); soon(); } });
            const sheet = CSSStyleSheet.prototype;
            for (const name of ["replaceSync", "insertRule", "deleteRule"]) {
                const original = sheet[name];
                sheet[name] = function (...args) { const result = original.apply(this, args); soon(); return result; };
            }
            const replace = sheet.replace;
            sheet.replace = function (...args) { const result = replace.apply(this, args); result.then(soon, () => {}); return result; };
        })();
        """

    static let viewportScript = #"return document.querySelector('meta[name="cuepad-viewport"]')?.content"#
}

/// 页面报来的底色（`LivePreview.groundWatch`）。单独一个对象：`WKUserContentController` 强持有接收方，接收方若是 `LivePreview` 就成了环。
final class GroundChannel: NSObject, WKScriptMessageHandler {
    static let name = "cuepadGround"
    weak var preview: LivePreview?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let css = message.body as? String else { return }
        preview?.paint(css)
    }
}
