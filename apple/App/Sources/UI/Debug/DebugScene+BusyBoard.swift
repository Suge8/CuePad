#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    static func seedBusyBoard(_ store: CueStore) async {
        guard args.busyBoard else { return }
        await running("推进中的演示任务") { try await busyBoard(store) }
    }

    private static func busyBoard(_ store: CueStore) async throws {
        let recorder = demoRecorder(store)
        guard try await store.sessionPage(SessionQuery(text: "share")).items.isEmpty else { return }
        let now = Date.now
        func session(_ id: String, _ state: WorkState, _ detail: String?, busy minutes: Double, earlier: [Double] = [], prompt: String, progress: String? = nil, subagents: [SubagentState]? = nil) async throws {
            let since = now.addingTimeInterval(-minutes * 60)
            _ = try await recorder.update(
                sessionID: id, state: state, detail: detail, title: id, directory: id,
                times: SessionTimes(stateSince: since, busySince: state == .interrupted ? nil : since), subagents: subagents)
            if let progress { try await store.writeProgress(progress, of: id, began: since) }
            let lastPrompt = String(localized: "先读一遍相关代码", table: "Demo")
            let said = earlier.map { (lastPrompt, $0) } + [(prompt, minutes)]
            let messages = said.enumerated().map { index, line in
                ChatMessage(sessionID: id, entryID: "said-\(index)", seq: Int64(index), role: .user, text: line.0, at: now.addingTimeInterval(-line.1 * 60))
            }
            try await store.writeTranscript(SessionTranscript(sessionID: id, messages: messages, recap: Recap(lastPrompt: lastPrompt, lastReply: String(localized: "读完了。", table: "Demo"), pendingPrompt: prompt)))
        }
        try await session("widget", .tool, "edit · Widgets/TaskEntry.swift", busy: 12, earlier: [170, 150, 95, 70, 40, 25], prompt: String(localized: "小组件里列出进行中的任务", table: "Demo"), progress: String(localized: "列表已能显示，在做没有任务时的样子", table: "Demo"))
        try await session("undo", .thinking, nil, busy: 3, earlier: [18], prompt: String(localized: "把连续拖拽合并成一条撤销记录", table: "Demo"), progress: String(localized: "多记一条的原因找到了，正在改", table: "Demo"))
        try await session("export", .delegating, nil, busy: 26, earlier: [40], prompt: String(localized: "导出 PNG 时保留透明背景", table: "Demo"), subagents: [
            SubagentState(name: String(localized: "渲染", table: "Demo"), role: String(localized: "工程师", table: "Demo"), phase: .known(.running), action: String(localized: "改 Exporter.render", table: "Demo"), startedAt: now.addingTimeInterval(-600)),
            SubagentState(name: String(localized: "截图对比", table: "Demo"), role: String(localized: "哨兵", table: "Demo"), phase: .known(.running), action: String(localized: "运行 pnpm test export", table: "Demo"), startedAt: now.addingTimeInterval(-300)),
        ])
        try await session("share", .interrupted, nil, busy: 48, earlier: [90, 60], prompt: String(localized: "分享扩展一次收多张图片", table: "Demo"))
        try await session("gateway", .tool, "bash · pnpm test -- auth", busy: 7, earlier: [35, 20], prompt: String(localized: "换成统一网关并跑测试", table: "Demo"), progress: String(localized: "三处登录已换好，还有一条测试没过", table: "Demo"))
        let tasks = try await store.tasks(.todo).flatMap(\.tasks)
        func task(_ prefix: String) -> Card? { tasks.first { $0.parentID == nil && $0.body.hasPrefix(prefix) } }
        for (prefix, id) in [(String(localized: "小组件显示进行中的任务", table: "Demo"), "widget"), (String(localized: "撤销栈合并连续拖拽", table: "Demo"), "undo"), (String(localized: "导出 PNG 时保留透明背景", table: "Demo"), "export"), (String(localized: "分享扩展支持多张图片", table: "Demo"), "share")] {
            if let card = task(prefix) { try await store.linkCard(card.id, toSession: id) }
        }
        guard let mute = task(String(localized: "登录回调改走统一网关", table: "Demo")) else { return }
        let first = try await store.createTask(String(localized: "列出所有回调地址", table: "Demo"), under: mute.id)
        let second = try await store.createTask(String(localized: "换成统一网关并跑测试", table: "Demo"), under: mute.id)
        _ = try await store.createTask(String(localized: "补超时重试的用例", table: "Demo"), under: mute.id)
        try await store.linkCard(first.id, toSession: "gateway")
        await Task.wait(for: .seconds(3))
        try await store.setStatus(first.id, .done)
        try await store.linkCard(second.id, toSession: "gateway")
    }

    static func seedCanvasSteps(_ store: CueStore) async {
        guard args.canvasSteps else { return }
        await running("画布任务的子任务") { try await canvasSteps(store) }
    }

    private static func canvasSteps(_ store: CueStore) async throws {
        guard let canvas = try await store.tasks(.inProgress, .todo).flatMap(\.tasks).first(where: { $0.body.hasPrefix(String(localized: "画布缩放锚点跟随指针", table: "Demo")) }),
              try await store.children(of: canvas.id).isEmpty else { return }
        try await store.updateCard(canvas.id) {
            $0.rest = String(localized: "缩放时以指针所在的点为锚点，指针下的那块内容不动、四周跟着放大缩小\n触控板捏合、⌘ 加滚轮、双击放大三种入口都要对，缩放到边界时不回弹", table: "Demo")
        }
        let first = try await store.createTask(String(localized: "复现缩放时画布跳动\n在 200% 以上连续捏合，记下画布偏移", table: "Demo"), under: canvas.id)
        _ = try await store.createTask(String(localized: "以指针为锚点换算平移", table: "Demo"), under: canvas.id)
        _ = try await store.createTask(String(localized: "捏合、滚轮、双击各补一个用例", table: "Demo"), under: canvas.id)
        try await store.setStatus(first.id, .done)
    }
}
#endif
