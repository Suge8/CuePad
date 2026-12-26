#if DEBUG
import CueStore
import CueText
import Foundation

/// `-CuePadNightBoard YES`：一晚上十一件在跑、四件等你的看板。三个项目，八件挤在一个项目里；开工时间从三分钟到八小时不等，一件没了动静、一件两步同时在跑，做完的几件落在最近一小时里。
/// 不配 `-CuePadDemo`：库里只有这些。
extension DebugScene {
    private struct NightTask {
        let id: String, title: String, project: String, minutes: Double, state: WorkState
        var detail: String?, prompt = "", context: Double = 0.12, steps: (done: Int, total: Int)?
        var agents: [(name: String, action: String)] = []
        /// 等你的：停下来多久了、问什么
        var waited: Double?, question: Question?, reply: String?
        /// 多久没动静了
        var quiet: Double?
        /// 同时在做的另一步：它自己的会话
        var beside: (step: String, minutes: Double, detail: String)?
    }

    private static let nightTasks: [NightTask] = [
        NightTask(id: "release", title: "发版 2.4", project: "CuePad", minutes: 130, state: .waitingForUser, waited: 26,
                  question: Question(promptID: "night-release", kind: .select, text: "把 2.4 转正给所有人吗？", options: ["先不转", "转正"])),
        NightTask(id: "landing", title: "落地页换新截图", project: "CuePad", minutes: 52, state: .waitingForUser, waited: 12,
                  question: Question(promptID: "night-landing", kind: .select, text: "截图用浅色还是深色？", options: ["浅色", "深色", "各一张"])),
        NightTask(id: "covers", title: "小红书封面三版", project: "自媒体", minutes: 95, state: .settled, waited: 40, reply: "三版封面都出好了，第二版标题最大。选哪版？"),
        NightTask(id: "import", title: "导入旧对话", project: "FriedBun", minutes: 190, state: .error, detail: "Monthly usage limit reached.", waited: 118),
        NightTask(id: "motion", title: "做完成与状态动效", project: "CuePad", minutes: 24, state: .tool, detail: "edit · BoardFlight.swift", prompt: "比如说会话我点完成，它应该有一个动效", context: 0.48),
        NightTask(id: "light", title: "修好工作中卡缺流光", project: "CuePad", minutes: 24, state: .tool, detail: "bash · xc.sh perf idle mac", prompt: "为什么这个检查AI自动化的卡没有流光"),
        NightTask(id: "field", title: "修好输入框难点中", project: "CuePad", minutes: 35, state: .tool, detail: "read · Composer.swift", prompt: "我新建了一个会话，输入框很难点中"),
        NightTask(id: "tint", title: "修好浮层亮暗色错乱", project: "CuePad", minutes: 45, state: .tool, detail: "bash · xc.sh shot ab mac", prompt: "有时候会出这个 bug，浮层是亮的"),
        NightTask(id: "glass", title: "收口悬停与玻璃质感", project: "CuePad", minutes: 71, state: .thinking, prompt: "解，我觉得放一整轮吧"),
        NightTask(id: "memory", title: "收口并重做 Cue 记忆", project: "CuePad", minutes: 430, state: .thinking, prompt: "方向 2 看不出来怎么关", steps: (5, 7)),
        NightTask(id: "menus", title: "优化会话状态和右键菜单", project: "CuePad", minutes: 28, state: .thinking, prompt: "那没认出网页的会话上还有活预览", context: 0.49),
        NightTask(id: "polish", title: "三端界面打磨到获奖级", project: "CuePad", minutes: 126, state: .tool, detail: "bash · xc.sh test ios", prompt: "两件都按你的建议定", steps: (3, 5),
                  beside: ("手机的页头", 18, "edit · FloatingHeader.swift")),
        NightTask(id: "video", title: "AI 入门第一期视频规划", project: "自媒体", minutes: 64, state: .delegating, prompt: "先规划第一期", agents: [("craft", "等待基准渲染")]),
        NightTask(id: "browser", title: "AI 友好浏览器选型", project: "FriedBun", minutes: 3, state: .tool, detail: "grep · agent browser", prompt: "就是我现在想找几个 AI 友好的浏览器"),
        NightTask(id: "automation", title: "检查 AI 自动化", project: "FriedBun", minutes: 492, state: .tool, detail: "read · automations.json", prompt: "请深入学习视频中的 AI 自动化", context: 0.53, quiet: 42),
    ]

    private static let nightDone: [(title: String, project: String, took: Double, ago: Double, look: String?)] = [
        ("弹窗深浅跟着系统换", "CuePad", 38, 4, "浅色、深色各一张"), ("改了任务自动提醒会话", "CuePad", 96, 9, nil), ("三端玻璃收成一种", "CuePad", 142, 18, "三端放在一起"),
        ("编译缓存挪出检出", "CuePad", 21, 31, nil), ("选题表排到一月", "自媒体", 33, 44, nil),
    ]

    private static let nightTodo: [(title: String, project: String)] = [
        ("通话记录能按天翻", "CuePad"), ("导出诊断带上时间线", "CuePad"), ("快捷键列成一页", "CuePad"), ("iPad 分屏时的看板", "CuePad"),
        ("录一期后台 Agent", "自媒体"), ("整理旧素材", "自媒体"), ("把脚本搬到新 Mac", "FriedBun"), ("续费域名", "FriedBun"),
    ]

    static func seedNightBoard(_ services: AppServices) async throws {
        guard args.nightBoard else { return }
        let store = services.store
        try await keepDemoPresence(store)
        try await seedMacAgents(services)
        try await DemoLibrary.seedQuotas(store)
        guard try await store.projects().allSatisfy(\.isDefault) else { return }
        try await store.seed(projects: [
            SeedProject(name: "CuePad", icon: ProjectIcon.book.rawValue, color: "#8A8A84", pinned: true),
            SeedProject(name: "自媒体", icon: ProjectIcon.cube.rawValue, color: "#3F8FB8", pinned: false),
            SeedProject(name: "FriedBun", icon: ProjectIcon.paintbrush.rawValue, color: "#8A8A84", pinned: false),
        ], cards: [])
        let projects = Dictionary(uniqueKeysWithValues: try await store.projects().map { ($0.name, $0.id) }), now = Date.now
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let enabled = ago(600)
        _ = try await store.updateCueProfile { $0.hostID = "demo-mac"; $0.enabledAt = enabled }
        for todo in nightTodo.reversed() { _ = try await store.createTask(todo.title, in: projects[todo.project]!) }
        let recorder = demoRecorder(store)
        for task in nightTasks {
            let project = projects[task.project]!, card = try await store.createTask(task.title, in: project)
            let since = ago(task.waited ?? task.minutes)
            _ = try await recorder.update(
                sessionID: task.id, state: task.state, detail: task.question?.text ?? task.detail, failure: task.state == .error ? .quota : nil, title: task.title, directory: task.id,
                projectID: project, question: task.question,
                times: SessionTimes(stateSince: since, busySince: task.state.isWorking || task.state == .waitingForUser ? ago(task.minutes) : nil), turnStartedAt: ago(task.minutes),
                subagents: task.agents.map { SubagentState(name: $0.name, role: "工程师", phase: .known(.running), action: $0.action, startedAt: ago(20)) },
                modelState: demoModels(for: .pi), context: ContextUsage(tokens: Int(task.context * 200_000), window: 200_000, compactAt: 180_000), agent: .pi)
            var tools = task.quiet.map { _ in ChatMessage.Tools(steps: 1, items: [.init(kind: .read, target: "automations.json")]) }
            tools?.heardAt = task.quiet.map(ago)
            try await store.writeTranscript(SessionTranscript(
                sessionID: task.id, messages: [],
                recap: Recap(lastPrompt: task.prompt, lastReply: task.reply, pendingPrompt: task.state.isWorking ? task.prompt : nil, pendingTools: tools)))
            if let steps = task.steps {
                for index in 1...steps.total {
                    let beside = index == steps.done + 2 ? task.beside : nil
                    let step = try await store.createTask(beside?.step ?? "第 \(index) 步", under: card.id)
                    if index <= steps.done { try await store.setStatus(step.id, .done) }
                    if index == steps.done + 1 { try await store.linkCard(step.id, toSession: task.id) }
                    if let beside {
                        _ = try await recorder.update(
                            sessionID: "\(task.id)-beside", state: .tool, detail: beside.detail, title: beside.step, directory: task.id, projectID: project,
                            times: SessionTimes(stateSince: ago(beside.minutes), busySince: ago(beside.minutes)), modelState: demoModels(for: .pi), agent: .pi)
                        try await store.linkCard(step.id, toSession: "\(task.id)-beside")
                    }
                }
            } else {
                try await store.linkCard(card.id, toSession: task.id)
            }
            try await store.seedTimes(card.id, startedAt: ago(task.minutes))
            if [.settled, .error].contains(task.state) { _ = try await store.leaveToYou(task.id) }
        }
        for done in nightDone.reversed() {
            let card = try await store.createTask(done.title, in: projects[done.project]!)
            var shots: [CueShot] = []
            if let look = done.look {
                let shot = try await seedEvidence(store, session: "done-\(done.title)", title: done.title, png: done.ago < 10 ? readmePNG() : widePNG())
                shots = [CueShot(preview: shot.id, look: look)]
            }
            _ = try await store.finishTask(card.id, evidence: ["改好并合并了"], shots: shots)
            try await store.seedTimes(card.id, startedAt: ago(done.ago + done.took), completedAt: ago(done.ago))
        }
        try await store.mark(.cueRead)
        try await store.setDemoCueState(.settled, context: CueContext(used: 70_000))
        try await settleDemoHosts(services)
    }
}
#endif
