#if os(macOS)
import WebKit

/// Agent 操作活预览的两段注入脚本，开页时注入每一个框（跨域的 iframe 也注入）。
/// `agent` 在自己的内容世界里：页面读不到、改不了引用表，DOM 共用；`hooks` 在页面的世界里包住控制台与请求，经消息送回原生（`LivePageRecord`）。
/// 包住 `console.*` 的代价：Safari 网页检查器里这些输出的出处显示成这段脚本。
enum LiveAgentScript {
    static let world = WKContentWorld.world(name: "cuepad-agent")

    static let hooks = "(() => {\n" + said + "\n" + hooksBody + "\n})();"

    private static let hooksBody = #"""
      const post = (level, text, source) => {
        try { webkit.messageHandlers.cuepadLog.postMessage({ level, text: String(text).slice(0, 2000), source: source ?? null, page: location.href }); } catch {}
      };
      const show = value => {
        if (value instanceof Error) return value.stack ? `${value.name}: ${value.message}\n${value.stack.split("\n").slice(0, 4).join("\n")}` : `${value.name}: ${value.message}`;
        if (typeof value === "object" && value !== null) { try { return JSON.stringify(value); } catch { return String(value); } }
        return String(value);
      };
      for (const level of ["error", "warn", "log", "info", "debug"]) {
        const original = console[level];
        console[level] = function (...args) { post(level, args.map(show).join(" ")); return original.apply(this, args); };
      }
      addEventListener("error", event => {
        const node = event.target;
        if (node && node !== window && node.tagName) post("network", say("unloaded", node.tagName.toLowerCase(), node.currentSrc || node.src || node.href || ""));
        else post("error", say("uncaught", event.error ? show(event.error) : event.message), event.filename ? `${event.filename}:${event.lineno}:${event.colno}` : null);
      }, true);
      addEventListener("unhandledrejection", event => post("error", say("rejection", show(event.reason))));
      addEventListener("securitypolicyviolation", event => post("error", say("csp", event.blockedURI || say("inline"), event.violatedDirective)));
      const pending = delta => { try { webkit.messageHandlers.cuepadLog.postMessage({ level: "pending", text: String(delta) }); } catch {} };
      const originalFetch = window.fetch;
      window.fetch = async function (input, init) {
        const url = typeof input === "string" ? input : input?.url ?? String(input);
        const method = (init?.method ?? input?.method ?? "GET").toUpperCase();
        pending(1);
        try {
          const response = await originalFetch.apply(this, arguments);
          if (response.status >= 400) post("network", `${method} ${url} → ${response.status} ${response.statusText}`.trim());
          return response;
        } catch (error) {
          if (error?.name !== "AbortError") post("network", `${method} ${url} → ${say("failed", error?.message ?? error)}`);
          throw error;
        } finally {
          pending(-1);
        }
      };
      const open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) { this.__cuepad = `${String(method).toUpperCase()} ${url}`; return open.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function () {
        pending(1);
        this.addEventListener("loadend", () => {
          pending(-1);
          if (this.status >= 400) post("network", `${this.__cuepad} → ${this.status}`);
          else if (this.status === 0) post("network", `${this.__cuepad} → ${say("failedBare")}`);
        });
        return send.apply(this, arguments);
      };
    """#

    static let agent = "(() => {\n" + said + "\n" + reading + "\n" + acting + "\n})();"

    /// 两段脚本回给 Agent 的话跟界面语言走：模板里的 {0}、{1}… 由 `say` 依次填进参数。
    private static let said = "const words = \(words);\n" + #"const say = (key, ...args) => words[key].replace(/\{(\d)\}/g, (_, i) => String(args[i]));"#

    private static var words: String {
        let (a, b, c) = ("{0}", "{1}", "{2}")
        let table = [
            "unloaded": String(localized: "载不出 <\(a)> \(b)"),
            "uncaught": String(localized: "未捕获：\(a)"),
            "rejection": String(localized: "未处理的 Promise 拒绝：\(a)"),
            "csp": String(localized: "CSP 拦下了 \(a)（\(b)）"),
            "inline": String(localized: "内联脚本"),
            "failed": String(localized: "失败：\(a)"),
            "failedBare": String(localized: "失败"),
            "disabledClick": String(localized: "\(a) 是禁用的，点不了"),
            "noSize": String(localized: "\(a) 没有大小，点不到"),
            "blocked": String(localized: "\(a) 被 <\(b)> 挡住了，点不到：先关掉挡着的（弹层、遮罩），或等它消失"),
            "characters": String(localized: "\(a) 个字符"),
            "disabledFill": String(localized: "\(a) 是禁用的，填不了"),
            "readOnly": String(localized: "\(a) 是只读的，填不了"),
            "noOption": String(localized: "\(a) 没有「\(b)」这一项，可选：\(c)"),
            "chose": String(localized: "\(a) 选了「\(b)」"),
            "notTextFile": String(localized: "\(a) 不是能填字的输入框：用 cuepad live upload"),
            "notTextClick": String(localized: "\(a) 不是能填字的输入框：用 cuepad live click"),
            "notInput": String(localized: "\(a) 不是输入框"),
            "filled": String(localized: "\(a) 填成了 \(b)"),
            "submitted": String(localized: "，提交了表单"),
            "clickedIt": String(localized: "，点了它"),
            "focused": String(localized: "，焦点到了 \(a)"),
            "page": String(localized: "页面"),
            "listSeparator": String(localized: "、"),
            "pressed": String(localized: "在 \(a) 上按了 \(b)"),
            "prevented": String(localized: "（页面拦下了默认动作）"),
            "frameHidden": String(localized: "这个框看不见"),
            "notFile": String(localized: "\(a) 不是文件框（快照里带 [file] 的那个才是）"),
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: table, options: .sortedKeys), as: UTF8.self)
    }

    private static let acting = #"""
      // 与快照里那一行同一个说法
      const describe = el => {
        const role = roleOf(el);
        const name = role && role !== "generic" ? nameOf(el, role) : textOf(el);
        return (role && role !== "presentation" && role !== "none" ? role : "generic") + (name ? " " + quote(name) : "");
      };

      // 高亮与点选同一套画法（`LivePick.ring`、`LivePick.tag`）：一圈框加框外的标签，约 1 秒后淡掉；截图前清掉
      const mark = (el, word, tint, ink) => {
        const rect = el.getBoundingClientRect();
        const pad = \#(LivePick.pad), gap = \#(LivePick.gap);
        const radius = parseFloat(getComputedStyle(el).borderTopLeftRadius) || 0;
        const layer = document.createElement("div");
        layer.setAttribute("data-cuepad-mark", "");
        layer.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147483647;transition:opacity .3s";
        const box = document.createElement("div");
        box.style.cssText = `\#(LivePick.ring)`;
        Object.assign(box.style, { left: rect.left - pad + "px", top: rect.top - pad + "px", width: rect.width + 2 * pad + "px", height: rect.height + 2 * pad + "px", borderRadius: radius + pad + "px" });
        const label = document.createElement("div");
        label.style.cssText = `\#(LivePick.tag)`;
        label.textContent = word;
        layer.append(box, label);
        document.documentElement.append(layer);
        const height = label.offsetHeight, above = rect.top - pad - gap - height;
        label.style.top = (above >= gap ? above : Math.min(rect.bottom + pad + gap, innerHeight - height - gap)) + "px";
        label.style.left = Math.max(gap, Math.min(rect.left - pad, innerWidth - label.offsetWidth - gap)) + "px";
        // 窗口被挡住、预览收着时 WebKit 停掉页面动画：淡出停住也照样按时拿掉
        setTimeout(() => { layer.style.opacity = 0; }, 800);
        setTimeout(() => layer.remove(), 1200);
      };
      const clearMarks = () => document.querySelectorAll("[data-cuepad-mark]").forEach(node => node.remove());

      const topmost = (el, x, y) => {
        const root = el.getRootNode();
        let hit = (root.elementFromPoint ? root : document).elementFromPoint(x, y);
        while (hit?.shadowRoot && hit !== el) { const inner = hit.shadowRoot.elementFromPoint(x, y); if (!inner || inner === hit) break; hit = inner; }
        return hit;
      };
      const reachable = el => {
        el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
        if (el.disabled || el.getAttribute("aria-disabled") === "true") throw new Error(say("disabledClick", describe(el)));
        const rect = el.getBoundingClientRect();
        if (!rect.width || !rect.height) throw new Error(say("noSize", describe(el)));
        const x = Math.min(Math.max(rect.left + rect.width / 2, 1), innerWidth - 1), y = Math.min(Math.max(rect.top + rect.height / 2, 1), innerHeight - 1);
        const hit = topmost(el, x, y);
        if (hit && !el.contains(hit) && !hit.contains(el) && !(el.labels && [...el.labels].some(label => label.contains(hit)))) {
          const blocker = hit.localName + (hit.id ? "#" + hit.id : hit.classList[0] ? "." + hit.classList[0] : "");
          throw new Error(say("blocked", describe(el), blocker));
        }
        return { x, y };
      };

      // 原生点击之前先挂上听的：真实的按下到没到（没到说明原生事件没进这份文档，可以放心退回合成点击）、点击是不是落在这个元素上。
      // 原生事件在网页进程里排队派发，可能比问结果的这一句晚到：等到松开那一下再答，最多 1 秒
      let armed = null;
      const arm = ({ n }) => {
        const el = resolve(n);
        const { x, y } = reachable(el);
        const state = { el, down: null, clicked: false, up: false };
        const listen = event => {
          if (!event.isTrusted) return;
          if (event.type === "mousedown") state.down = event.composedPath()[0] ?? event.target;
          if (event.type === "click" && event.composedPath().includes(el)) state.clicked = true;
          if (event.type === "click" || event.type === "mouseup") state.up = true;
        };
        for (const type of ["mousedown", "mouseup", "click"]) addEventListener(type, listen, true);
        armed = { state, listen };
        return { x, y, did: describe(el) };
      };
      const disarm = async () => {
        if (!armed) return { seen: false, got: false };
        const { state, listen } = armed;
        for (let i = 0; i < 50 && !(state.up && (state.clicked || i > 2)); i++) await new Promise(done => setTimeout(done, 20));
        for (const type of ["mousedown", "mouseup", "click"]) removeEventListener(type, listen, true);
        armed = null;
        const where = state.down instanceof Element ? state.down.localName + (state.down.id ? "#" + state.down.id : "") : null;
        return { seen: state.down !== null, got: state.clicked, where };
      };

      const click = ({ n }) => {
        const el = resolve(n);
        const { x, y } = reachable(el);
        const init = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, button: 0, view: window };
        const pointer = { ...init, pointerId: 1, pointerType: "mouse", isPrimary: true };
        el.dispatchEvent(new PointerEvent("pointerover", pointer));
        el.dispatchEvent(new MouseEvent("mouseover", init));
        el.dispatchEvent(new PointerEvent("pointermove", pointer));
        el.dispatchEvent(new MouseEvent("mousemove", init));
        el.dispatchEvent(new PointerEvent("pointerdown", { ...pointer, buttons: 1 }));
        const down = el.dispatchEvent(new MouseEvent("mousedown", { ...init, buttons: 1 }));
        if (down) (el.closest("button, a, input, select, textarea, [tabindex], [contenteditable]") ?? el).focus?.({ preventScroll: true });
        el.dispatchEvent(new PointerEvent("pointerup", pointer));
        el.dispatchEvent(new MouseEvent("mouseup", init));
        el.click();
        return { did: describe(el) };
      };

      const held = el => {
        const value = el.isContentEditable ? el.innerText.replace(/\n$/, "") : el.value;
        return { value, shown: el.type === "password" ? say("characters", value.length) : quote(clip(value, 80)) };
      };

      const fill = ({ n, text }) => {
        const el = resolve(n);
        el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
        if (el.disabled || el.getAttribute("aria-disabled") === "true") throw new Error(say("disabledFill", describe(el)));
        if (el.readOnly) throw new Error(say("readOnly", describe(el)));
        if (el.localName === "select") {
          const option = [...el.options].find(o => o.value === text || o.label === text || o.text.trim() === text);
          if (!option) throw new Error(say("noOption", describe(el), text, [...el.options].map(o => o.label).join(say("listSeparator"))));
          el.focus({ preventScroll: true });
          el.value = option.value;
          el.dispatchEvent(new Event("input", { bubbles: true }));
          el.dispatchEvent(new Event("change", { bubbles: true }));
          return { did: say("chose", describe(el), option.label), chose: true };
        }
        if (el.localName === "input" && ["checkbox", "radio", "file", "submit", "button", "reset", "image", "range", "color"].includes(el.type)) {
          throw new Error(say(el.type === "file" ? "notTextFile" : "notTextClick", describe(el)));
        }
        if (!el.isContentEditable && !("value" in el && (el.localName === "input" || el.localName === "textarea"))) throw new Error(say("notInput", describe(el)));
        el.focus({ preventScroll: true });
        if (el.isContentEditable) document.getSelection().selectAllChildren(el);
        else el.select?.();
        // execCommand 走浏览器自己的编辑：beforeinput、input 的 isTrusted 为真，React 的受控输入跟着更新；有的输入类型（email、number）不让选中，退回直接改值
        const edited = text ? document.execCommand("insertText", false, text) : document.execCommand("delete");
        if (!edited || held(el).value !== text) {
          const setter = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), "value")?.set;
          if (el.isContentEditable) el.textContent = text; else if (setter) setter.call(el, text); else el.value = text;
          el.dispatchEvent(new InputEvent("input", { bubbles: true, inputType: "insertText", data: text }));
        }
        el.dispatchEvent(new Event("change", { bubbles: true }));
        return { did: say("filled", describe(el), held(el).shown) };
      };

      // 输入框此刻的值（原生在 `fill` 之后、页面安定了再核对一遍）；下拉框与别的不算
      const value = ({ n }) => {
        const el = resolve(n);
        return el.isContentEditable || el.localName === "input" || el.localName === "textarea" ? { ...held(el), what: describe(el) } : {};
      };

      const focusable = () => [...document.querySelectorAll("a[href], button, input, select, textarea, [tabindex], [contenteditable]")]
        .filter(node => node.tabIndex >= 0 && !node.disabled && node.checkVisibility());
      const press = ({ n, key }) => {
        const el = n !== null ? resolve(n) : (document.activeElement ?? document.body);
        if (n !== null) el.focus({ preventScroll: true });
        const codes = { Enter: "Enter", Tab: "Tab", Escape: "Escape", Backspace: "Backspace", " ": "Space" };
        const code = codes[key] ?? (key.length === 1 ? (/[a-z]/i.test(key) ? "Key" + key.toUpperCase() : /\d/.test(key) ? "Digit" + key : "") : key);
        const init = { key, code, bubbles: true, cancelable: true, composed: true, view: window };
        const go = el.dispatchEvent(new KeyboardEvent("keydown", init));
        let effect = "";
        if (go) {
          const editable = el.isContentEditable || (["input", "textarea"].includes(el.localName) && "value" in el);
          if (key === "Enter" && el.localName === "input" && el.form) { el.form.requestSubmit(); effect = say("submitted"); }
          else if (key === "Enter" && el.localName === "textarea") { document.execCommand("insertText", false, "\n"); }
          else if (key === "Enter" && (el.localName === "button" || el.localName === "a" || roleOf(el) === "button" || roleOf(el) === "link")) { el.click(); effect = say("clickedIt"); }
          else if (key === "Tab") {
            const all = focusable();
            all[(all.indexOf(el) + 1) % all.length]?.focus();
            effect = say("focused", document.activeElement && document.activeElement !== document.body ? describe(document.activeElement) : say("page"));
          } else if (key === "Backspace" && editable) document.execCommand("delete");
          else if (key.length === 1 && editable) {
            el.dispatchEvent(new KeyboardEvent("keypress", init));
            document.execCommand("insertText", false, key);
          }
        }
        el.dispatchEvent(new KeyboardEvent("keyup", init));
        return { did: say("pressed", describe(el), key) + (go ? effect : say("prevented")), mark: n !== null };
      };

      const has = ({ text, selector }) => {
        if (selector) return [...document.querySelectorAll(selector)].some(el => el.checkVisibility());
        if ((document.body?.innerText ?? "").includes(text)) return true;
        const walker = document.createTreeWalker(document.documentElement, NodeFilter.SHOW_ELEMENT);
        for (let node = walker.currentNode; node; node = walker.nextNode()) if (node.shadowRoot?.textContent?.includes(text)) return true;
        return false;
      };

      const rect = ({ n }) => {
        const el = resolve(n);
        el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
        const box = el.getBoundingClientRect();
        return { x: box.left, y: box.top, width: box.width, height: box.height };
      };

      // 框在这一页里的内容区左上角（边框、内边距之内）；看不见的框报错
      const frameBox = ({ n }) => {
        const el = resolve(n);
        el.scrollIntoView({ block: "nearest", inline: "nearest", behavior: "instant" });
        const box = el.getBoundingClientRect(), style = getComputedStyle(el);
        if (!box.width || !box.height) throw new Error(say("frameHidden"));
        return { x: box.left + el.clientLeft + parseFloat(style.paddingLeft), y: box.top + el.clientTop + parseFloat(style.paddingTop) };
      };
      const hitsFrame = ({ n, x, y }) => topmost(resolve(n), x, y) === resolve(n);

      const chooseFile = ({ n }) => {
        const el = resolve(n);
        if (el.localName !== "input" || el.type !== "file") throw new Error(say("notFile", describe(el)));
        reachable(el);
        el.click();
        return { did: describe(el), multiple: el.multiple };
      };
      const files = ({ n }) => [...resolve(n).files].map(file => file.name);

      const markRef = ({ n, word, tint, ink }) => { mark(resolve(n), word, tint, ink); return true; };

      globalThis.cue = { token, snapshot, click, arm, disarm, fill, value, press, has, rect, frameBox, hitsFrame, chooseFile, files, markRef, clearMarks };
      try { webkit.messageHandlers.cuepadAgent.postMessage({ hello: token, url: location.href, main: window === top }); } catch {}
    """#
}
#endif
