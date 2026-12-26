#if os(macOS)
import AppKit
import CueStore
import WebKit

extension LivePreview {

    func agentAct(_ act: Act) async throws -> LiveChannel.Reply {
        let colors = pickColors
        let mark = (tint: colors["tint"] ?? "", ink: colors["ink"] ?? "")
        try await agentReady()
        try requireLocal()
        let waited = try await waitForUser()
        try requireLocal()
        let start = record.end, from = web.url
        agent.acting = true
        defer { agent.acting = false }
        var text: String
        switch act {
        case .click(let ref): text = try await click(ref, mark: mark)
        case .fill(let ref, let value): text = try await fill(ref, value, mark: mark)
        case .press(let key, let ref): text = try await press(key, ref, mark: mark)
        case .upload(let ref, let files): text = try await upload(ref, files, mark: mark)
        case .eval(let code): text = try await evaluate(code)
        }
        await settle()
        if case .fill(let ref, let value) = act { text = await verified(ref, value, did: text) }
        if waited > .milliseconds(100) { text += " (waited \(Self.seconds(waited)) for the user to stop)" }
        if let url = web.url, url != from {
            text += "\nPage is now at \(url.absoluteString)"
            if !LiveAddress.isLocal(url) { text += "\nThis is a remote address: no more actions on it; snapshot, screenshot, and console still work" }
        }
        let fresh = record.unseen(from: start)
        if !fresh.isEmpty {
            let shown = fresh.prefix(5)
            text += "\nNew console errors and warnings after this: \(fresh.count)\n" + shown.map { record.entry($0).line }.joined(separator: "\n")
            if fresh.count > shown.count { text += "\n…\(fresh.count - shown.count) more: cuepad live console" }
            record.markSeen(shown)
        }
        return .done(text, LiveChannel.Info(url: web.url?.absoluteString))
    }

    func click(_ ref: String, mark: (tint: String, ink: String)) async throws -> String {
        let target = try target(ref)
        var how = ""
        let described: String
        // 网页引擎按整台 Mac 此刻按着的鼠标键派指针事件：别的键按着时松开这一下，页面收不到 pointerup、从此当成一直按着，后面的点击全丢
        let shown = web.window != nil
        if shown, NSEvent.pressedMouseButtons == 0 {
            let armed = try await call("return cue.arm({ n })", ["n": target.n], in: target.document)
            described = armed["did"] as? String ?? ""
            let point: CGPoint
            do {
                point = try await mainPoint(of: target, CGPoint(x: armed["x"] as? Double ?? 0, y: armed["y"] as? Double ?? 0))
            } catch {
                _ = try? await call("return await cue.disarm()", in: target.document)
                throw error
            }
            nativeClick(at: point)
            do {
                let landed = try await call("return await cue.disarm()", in: target.document, stopsOnAsk: true, stopsOnLeave: true)
                if landed["seen"] as? Bool != true {
                    _ = try await call("return cue.click({ n })", ["n": target.n], in: target.document, stopsOnAsk: true)
                    how = " (the real mouse event didn’t reach the page, so it fell back to a scripted click)"
                } else if landed["got"] as? Bool != true {
                    how = " (pressed, but the click landed on <\(landed["where"] as? String ?? "?")> instead: the page may have replaced it mid-press; take a snapshot)"
                }
            } catch is AskPending {
            } catch is PageLeft {}
        } else {
            do {
                let done = try await call("return cue.click({ n })", ["n": target.n], in: target.document, stopsOnAsk: true)
                described = done["did"] as? String ?? ""
            } catch is AskPending {
                described = ref
            }
            how = " (\(shown ? "a mouse button is held down on this Mac" : "the user doesn’t have the preview open"), so a scripted click was used)"
        }
        await flash(target, String(localized: "Agent 点"), mark)
        return "Clicked \(described)\(how)"
    }

    func fill(_ ref: String, _ value: String, mark: (tint: String, ink: String)) async throws -> String {
        let target = try target(ref)
        let done = try await call("return cue.fill({ n, text })", ["n": target.n, "text": value], in: target.document)
        await flash(target, done["chose"] as? Bool == true ? String(localized: "Agent 选") : String(localized: "Agent 填"), mark)
        return done["did"] as? String ?? ""
    }

    private func verified(_ ref: String, _ value: String, did: String) async -> String {
        let current = await untilCurrent()
        // 弹着对话框时脚本停着，读不了
        guard asks.isEmpty else { return did }
        guard let target = try? target(ref), let kept = try? await call("return cue.value({ n })", ["n": target.n], in: target.document, within: .seconds(1)) else {
            return did + "\nThe field was gone after filling, so the value couldn’t be verified: check with cuepad live snapshot"
        }
        guard let now = kept["value"] as? String else { return did }
        if now != value.replacingOccurrences(of: "\r\n", with: "\n") {
            return "\(kept["what"] as? String ?? ref) didn’t take the text: once the page settled its value was \(kept["shown"] as? String ?? ""), not what was filled"
        }
        return current ? did : did + "\nThe page is still changing, so the value couldn’t be verified"
    }

    func press(_ key: String, _ ref: String?, mark: (tint: String, ink: String)) async throws -> String {
        guard key.count == 1 || Self.keys.contains(key) else {
            throw LiveRefusal("Unknown key “\(key)”: use \(Self.keys.joined(separator: ", ")) or a single character")
        }
        if let ref {
            let target = try target(ref)
            let done = try await call("return cue.press({ n, key })", ["n": target.n, "key": key], in: target.document)
            await flash(target, String(localized: "Agent 按 \(key)"), mark)
            return done["did"] as? String ?? ""
        }
        guard let main = record.main, let document = record.documents[main] else { throw LiveRefusal("The page hasn’t loaded yet") }
        let done = try await call("return cue.press({ n: null, key })", ["key": key], in: document)
        return done["did"] as? String ?? ""
    }

    static let keys = ["Enter", "Tab", "Escape", "Backspace", "Delete", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown", "Space"]

    func upload(_ ref: String, _ uploads: [LiveChannel.Upload], mark: (tint: String, ink: String)) async throws -> String {
        let target = try target(ref)
        let files = try keep(uploads)
        agent.upload = files
        defer { agent.upload = nil }
        // 脚本里点文件框照样弹得出选文件（WebKit 把原生调的脚本当作用户手势）：要文件的那一下由 UI 代理交出 `agent.upload`
        let done = try await call("return cue.chooseFile({ n })", ["n": target.n], in: target.document)
        if files.count > 1, done["multiple"] as? Bool != true { throw LiveRefusal("This file input takes one file; got \(files.count)") }
        let deadline = ContinuousClock.now + .seconds(3)
        while agent.upload != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard agent.upload == nil else { throw LiveRefusal("Clicked the file input, but the page didn’t ask for a file") }
        await flash(target, String(localized: "Agent 交文件"), mark)
        return "\(done["did"] as? String ?? "") got \(files.count) files: \(files.map(\.lastPathComponent).joined(separator: ", "))"
    }

    private func keep(_ uploads: [LiveChannel.Upload]) throws -> [URL] {
        let folder = uploadFolder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try uploads.enumerated().map { index, upload in
            let name = URL(filePath: upload.name).lastPathComponent
            guard !name.isEmpty, name != "..", name != "." else { throw LiveRefusal("Invalid file name: \(upload.name)") }
            let place = folder.appending(path: "\(index)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let url = place.appending(path: name)
            try upload.data.write(to: url)
            return url
        }
    }

    /// 没写 return 的当一个表达式算（`document.title`），写了的是函数体；当表达式语法不通时再当函数体（语法错在执行之前报，前一次什么也没跑），
    /// 那一次的语法错页面会当成未捕获的错报一条（"Script error."），不算这一下的新报错。
    private func evaluate(_ code: String) async throws -> String {
        let wrap = { (body: String) in "const value = await (async () => {\n\(body)\n})();\nif (value === undefined) return 'undefined';\ntry { return JSON.stringify(value) ?? String(value); } catch { return String(value); }" }
        let run = { (body: String) in try await self.bounded(.seconds(10)) { try await self.web.callAsyncJavaScript(wrap(body), arguments: [:], in: nil, contentWorld: .page) } }
        let value: Any?
        do {
            if code.contains(/\breturn\b/) {
                value = try await run(code)
            } else {
                let before = record.end
                do {
                    value = try await run("return (\n\(code)\n);")
                } catch let error where Self.message(error).hasPrefix("SyntaxError") {
                    record.markSeen(record.unseen(from: before))
                    value = try await run(code)
                }
            }
        } catch let error as LiveRefusal {
            throw error
        } catch {
            throw LiveRefusal("The page threw: \(Self.message(error))")
        }
        let text = value as? String ?? "\(value ?? "null")"
        guard text.utf8.count > Self.evalLimit else { return text }
        let cut = String(decoding: text.utf8.prefix(Self.evalLimit), as: UTF8.self).trimmingCharacters(in: .init(charactersIn: "\u{FFFD}"))
        return cut + "\n…(cut at 8 KB of \(text.utf8.count / 1024) KB)"
    }

    private func flash(_ target: Aim, _ word: String, _ mark: (tint: String, ink: String)) async {
        // 弹着对话框时页面的脚本停着，画不上
        guard asks.isEmpty else { return }
        _ = try? await call("return cue.markRef({ n, word, tint, ink })", ["n": target.n, "word": word, "tint": mark.tint, "ink": mark.ink], in: target.document, within: .seconds(1))
    }

    /// 合成的 NSEvent 直接交给网页视图，不经窗口派发：页面里 `isTrusted` 为真，不动用户的指针，窗口不用在前、不抢焦点。
    private func nativeClick(at point: CGPoint) {
        guard let window = web.window else { return }
        let zoom = web.pageZoom * web.magnification
        let inView = CGPoint(x: point.x * zoom, y: web.isFlipped ? point.y * zoom : web.bounds.height - point.y * zoom)
        let location = web.convert(inView, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            if type == .leftMouseDown { web.mouseDown(with: event) } else { web.mouseUp(with: event) }
        }
    }

    func mainPoint(of target: Aim, _ point: CGPoint) async throws -> CGPoint {
        var point = point, token = target.token
        while let host = agent.page?.hosts[token] {
            guard let parent = record.documents[host.parent] else { throw LiveRefusal("The frame holding \(target.ref) is gone: run cuepad live snapshot again") }
            let box = try await call("return cue.frameBox({ n })", ["n": host.frame], in: parent)
            point.x += box["x"] as? Double ?? 0
            point.y += box["y"] as? Double ?? 0
            let hits = try await call("return { hit: cue.hitsFrame({ n, x, y }) }", ["n": host.frame, "x": point.x, "y": point.y], in: parent)
            guard hits["hit"] as? Bool == true else { throw LiveRefusal("The frame holding \(target.ref) is covered and can’t be clicked: close what’s on top first") }
            token = host.parent
        }
        guard token == record.main else { throw LiveRefusal("The frame holding \(target.ref) isn’t attached to the main page: run cuepad live snapshot again") }
        return point
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(40))
        let deadline = ContinuousClock.now + .seconds(5)
        while (web.isLoading || record.pending > 0) && asks.isEmpty && ContinuousClock.now < deadline && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(30))
    }
}
#endif
