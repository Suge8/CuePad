#if DEBUG
import CueStore
import CueText
import Foundation

extension DebugScene {
    static func seedBindings(_ store: CueStore, projects: [Project]) async throws {
        try await store.publishDirectoryBindings(host: "demo-mac")
        let directories = try await store.projectDirectories()
        let others = projects.filter { $0.name != "CuePad" }.map(\.id)
        for id in others { try await store.setDirectory(nil, for: id) }
        try await store.publishDirectoryBindings(host: "demo-air")
        for id in others { if let directory = directories[id] { try await store.setDirectory(directory, for: id) } }
    }

    /// 演示会话做的是哪件事：在宿主判之前（`settleDemoHosts`）挂上，宿主补任务那一处（`fillTask`）就不再给它们各补一件空的。
    /// 交回挂之前的待办，`seedTaskStates` 按它挑哪几件改状态。
    static func seedTaskSessions(_ store: CueStore) async throws -> [Card] {
        let tasks = try await store.tasks(.todo).flatMap(\.tasks)
        func send(_ prefix: String, to session: String) async throws {
            guard let task = tasks.first(where: { $0.body.hasPrefix(prefix) }) else { return }
            _ = try await store.recordSend(task.body, to: SendTarget(kind: .piSession, name: session, ref: session), card: task.id)
        }
        try await send(String(localized: "复现乱序", table: "Demo"), to: "piwork")
        try await send(String(localized: "投送队列超时报错不发键", table: "Demo"), to: "notes")
        try await send(String(localized: "导入旧数据时保留回收站", table: "Demo"), to: "billing")
        try await send(String(localized: "改成按首次加入时间排序", table: "Demo"), to: "atlas")
        try await send(String(localized: "部署到预发环境", table: "Demo"), to: "deploy")
        try await send(String(localized: "挪到新分支", table: "Demo"), to: "rename")
        try await send(String(localized: "写提交说明", table: "Demo"), to: "notes-edit")
        try await send(String(localized: "钥匙串读不到令牌", table: "Demo"), to: "keychain-old")
        try await send(String(localized: "钥匙串读不到令牌", table: "Demo"), to: "keychain")
        return tasks
    }

    static func seedTaskStates(_ store: CueStore, projects: [Project], tasks: [Card]) async throws {
        if let reproduce = tasks.first(where: { $0.body.hasPrefix(String(localized: "复现乱序", table: "Demo")) }) { try await store.setStatus(reproduce.id, .done) }
        await Task.wait(for: .milliseconds(5))
        _ = try await demoRecorder(store).update(
            sessionID: "notes", state: .settled, title: "notes", directory: "notes", projectID: projects.first { $0.name == "Career" }?.id,
            times: SessionTimes(stateSince: .now.addingTimeInterval(-6 * 60), busySince: nil), modelState: demoModels, commands: demoCommands)
        let cuepad = tasks.filter { $0.projectID == projects.first { $0.name == "CuePad" }?.id && !$0.body.hasPrefix(String(localized: "投送队列超时报错不发键", table: "Demo")) }
        if let started = cuepad.first { try await store.setStatus(started.id, .inProgress) }
        if let canvas = tasks.first(where: { $0.body.hasPrefix(String(localized: "画布缩放锚点跟随指针", table: "Demo")) }) { try await store.setStatus(canvas.id, .inProgress) }
        if cuepad.count > 1 { try await store.setStatus(cuepad[1].id, .done) }
        for name in ["Flow", String(localized: "圆桌", table: "Demo")] {
            guard let task = tasks.last(where: { $0.projectID == projects.first { $0.name == name }?.id }) else { continue }
            await Task.wait(for: .milliseconds(5))
            try await store.setStatus(task.id, .done)
        }
    }

    static func seedPreviews(_ store: CueStore, now: Date) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "cuepad-demo-previews", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let page = directory.appending(path: "login-v2.html")
        let shot = directory.appending(path: "login-mobile.png")
        let report = directory.appending(path: "review.md")
        let change = directory.appending(path: "login.diff")
        try Self.loginPage.write(to: page, atomically: true, encoding: .utf8)
        try Self.loginDiff.write(to: change, atomically: true, encoding: .utf8)
        try Self.review.write(to: report, atomically: true, encoding: .utf8)
        try Self.screenshotPNG()?.write(to: shot)
        let reply = """
            \(notesPreviewReply)
            ![\(String(localized: "登录页", table: "Demo"))](\(page.path)) ![\(String(localized: "手机上", table: "Demo"))](\(shot.path))

            \(String(localized: "错误提示从弹窗改成了输入框下的一行字：", table: "Demo"))
            ![\(String(localized: "改动", table: "Demo"))](\(change.path))
            ![\(String(localized: "评审结论", table: "Demo"))](\(report.path))
            """
        let asked = Date.now.addingTimeInterval(-50)
        let screenshot = try screenshotMarkup(store), pdf = try demoPDF(store)
        let looked = try [Self.screenshotPNG()].compactMap { $0 }.map { try store.files.store($0) }
            + [(1600, 240, 0.08), (300, 1400, 0.5), (1800, 200, 0.75), (900, 700, 0.35)].compactMap { try Self.swatchPNG(width: $0.0, height: $0.1, hue: $0.2).map { try store.files.store($0) } }
        let messages = [
            ChatMessage(
                sessionID: "notes", entryID: "u9", seq: 8, role: .user, text: String(localized: "把登录页的新样子、手机上的截图和评审结论发给我看看，样子参考这张", table: "Demo") + (screenshot.map { "\n" + $0 } ?? "")
                    + "\n" + pdf.markup,
                at: asked),
            ChatMessage(
                sessionID: "notes", entryID: "p9", seq: 9, role: .pi, text: reply, at: .now, tools: .init(steps: 2, items: [
                    .init(kind: .command, target: "npx playwright screenshot --device 'iPhone 15' login-v2.html login-mobile.png"),
                    .init(kind: .read, target: "login-mobile.png", images: looked),
                ], cache: .init(context: 164_000, warmUntil: .now.addingTimeInterval(-3_600))), roundStartedAt: asked),
        ]
        try await store.writeTranscript(SessionTranscript(
            sessionID: "notes", messages: messages,
            recap: Recap(lastPrompt: messages[0].text, lastReply: messages.last?.text)))
        let id = "notes-edit"
        guard let state = try await store.sessionItems(sessionIDs: [id])[id]?.state else { return }
        try await store.writeTranscript(SessionTranscript(
            sessionID: id,
            messages: [ChatMessage(sessionID: id, entryID: "p1", seq: 1, role: .pi, text: state.lastReply ?? "", at: now, tools: .init(steps: 0, items: [], cache: .init(context: 48_000, warmUntil: now.addingTimeInterval(9 * 60))))],
            recap: Recap(lastPrompt: state.lastPrompt, lastReply: state.lastReply, pendingPrompt: state.pendingPrompt, pendingTools: state.pendingTools, answeredAt: state.answeredAt)))
    }

}
#endif
