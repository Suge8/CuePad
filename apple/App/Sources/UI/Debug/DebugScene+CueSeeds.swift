#if DEBUG
import CueStore
import CueText
import SwiftUI

extension DebugScene {
    static var demoMemory: [SeedCueLine] {
        let day: TimeInterval = 24 * 3600
        return [
            SeedCueLine(
                String(localized: "回复要短，先说结论", table: "Demo"),
                said: String(localized: "每次都写这么长，我就想先知道结果", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-80 * day)),
            SeedCueLine(
                String(localized: "圆桌的预发环境是 staging-2，正式环境要过 CI 才部署", table: "Demo"),
                said: String(localized: "预发一直是 staging-2 那台，正式的等 CI 过了再上", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-60 * day)),
            SeedCueLine(
                String(localized: "部署前先在测试群说一声，等有人回了再推；周五下午之后不发版，紧急修复除外", table: "Demo"),
                said: String(localized: "以后发之前群里说一声，周五下午就别发了", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-40 * day)),
            SeedCueLine(
                String(localized: "住在上海，晚上十一点以后别叫醒", table: "Demo"),
                said: String(localized: "我在上海，十一点以后就别叫我了", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-33 * day)),
            SeedCueLine(
                String(localized: "CuePad 的发布只在干净检出里跑 release，对外发布要先问", table: "Demo"),
                said: String(localized: "发版用干净的检出跑，往外发先问我一声", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-21 * day)),
            SeedCueLine(
                String(localized: "测试只用替身，不向别的应用发键鼠事件", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-15 * day)),
            SeedCueLine(
                String(localized: "提交信息用中文，一个提交只做一件事", table: "Demo"),
                said: String(localized: "提交信息写中文吧，别一次塞一堆", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-9 * day)),
            SeedCueLine(
                String(localized: "atlas 会话用 Claude，别的用默认模型", table: "Demo"),
                said: String(localized: "atlas 就一直用 Claude 好了", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-4 * day)),
            SeedCueLine(
                String(localized: "周会是每周一上午十点", table: "Demo"),
                said: String(localized: "我们周一上午十点开周会", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-3 * day)),
            SeedCueLine(
                String(localized: "改界面之前先拍改前截图，深浅色各一张；做完拍改后的放在一起比", table: "Demo"),
                said: String(localized: "先截个图啊，不然我看不出你改了啥", table: "Demo"),
                source: .you, createdAt: .now.addingTimeInterval(-2 * day)),
        ]
    }

    static func deployShots(_ store: CueStore) async throws -> [CueShot] {
        let sent = try await store.previews(of: "deploy")
        return [(String(localized: "预发上的发言顺序", table: "Demo"), String(localized: "预发上 6 人的发言顺序", table: "Demo")), (String(localized: "重连测试报告", table: "Demo"), String(localized: "重连用例 4 个都过了", table: "Demo"))].compactMap { title, look in
            sent.first { $0.title == title }.map { CueShot(preview: $0.id, look: look) }
        }
    }

    static func seedLongCueChat(store: CueStore) async throws {
        let asks = [String(localized: "今天先看哪件？", table: "Demo"), String(localized: "把计费那个会话的进展说一下", table: "Demo"), String(localized: "圆桌的预发什么时候能好？", table: "Demo"), String(localized: "帮我记一下：周五不发版", table: "Demo"), String(localized: "README 截图换完了吗？", table: "Demo"), String(localized: "重连用例加了几个？", table: "Demo")]
        let replies = [String(localized: "先看圆桌：乱序会影响所有 5 人以上的房间。", table: "Demo"), String(localized: "计费会话卡在额度接口的签名上，我让它先把请求原文打出来。", table: "Demo"), String(localized: "测试在跑，大概二十分钟后能部署到预发。", table: "Demo"),
                       String(localized: "记下了，周五不发版。", table: "Demo"), String(localized: "浅色那张换好了，深色的还在拍。", table: "Demo"), String(localized: "加了 2 个，第 3 个等排序改完再补。", table: "Demo")]
        let shot = CueFormat.imageMarkup(key: try store.files.store(stagingOrderPNG()))
        let chat = (0..<110).flatMap { round -> [(author: CueAuthor, text: String)] in
            let ask = round % 25 == 0 ? longChatPrompt(round) : String(localized: "第 \(round + 1) 句：", table: "Demo") + asks[round % asks.count]
            return [(.you, round % 15 == 7 ? ask + "\n" + shot : ask), (.cue, round % 3 == 0 ? replies[round % replies.count] : longChatReply(round))]
        }
        try await store.seed(cueChat: chat)
    }

    static func seedCueRows(_ services: AppServices) async {
        await running("Cue 行的演示数据") { try await seedCueRows(services.store) }
    }

    private static func seedCueRows(_ store: CueStore) async throws {
        guard try await store.sessionCount() == 0 else { return }
        _ = try await store.updateCueProfile { profile in
            profile.hostID = "demo-mac"
            profile.enabledAt = .now
        }
        try await store.recordMacPresence(host: "demo-mac", bootID: demoBoot) { true }
        let recorder = demoRecorder(store)
        let asked = String(localized: "加在「安装」后面吗？", table: "Demo")
        let rows: [(id: String, title: String, agent: AgentKind, state: WorkState, detail: String?, question: Question?, tokens: Int, model: Bool)] = [
            ("cue-pi-long", String(localized: "把 README 的截图换成 Swift 版并补上深色模式的那一张", table: "Demo"), .pi, .settled, nil, nil, 100_000, true),
            ("cue-codex-short", "greet", .codex, .waitingForUser, String(localized: "要覆盖 tests/test_greet.py 吗？", table: "Demo"), nil, 150_000, false),
            ("cue-codex-long", String(localized: "为 greet 添加 --upper 参数并验证测试输出原文", table: "Demo"), .codex, .tool, "bash · python3 -m unittest", nil, 188_000, true),
            ("cue-claude-short", "faq", .claudeCode, .settled, nil, nil, 150_000, false),
            ("cue-claude-long", String(localized: "评估 README 是否需要加一节 FAQ 并跑一遍测试", table: "Demo"), .claudeCode, .waitingForUser, asked,
             Question(promptID: "cuerows-confirm", kind: .confirm, text: asked), 100_000, false),
        ]
        for row in rows {
            _ = try await recorder.update(
                sessionID: row.id, state: row.state, detail: row.detail, title: row.title, directory: "greet", question: row.question,
                modelState: row.model ? demoModels(for: row.agent) : nil,
                context: ContextUsage(tokens: row.tokens, window: 200_000), agent: row.agent)
            try await store.writeTranscript(SessionTranscript(sessionID: row.id, messages: [], recap: Recap(lastPrompt: row.title, lastReply: String(localized: "好了", table: "Demo"))))
            let task = try await store.createTask(row.title)
            try await store.linkCard(task.id, toSession: row.id)
        }
        try await store.leaveToYou("cue-claude-short")
    }

    @discardableResult
    static func seedEvidence(_ store: CueStore, session: String, title: String, png: Data, first: Bool = false) async throws -> PreviewItem {
        let file = FileManager.default.temporaryDirectory.appending(path: "cuepad-demo-\(session).png")
        try png.write(to: file)
        return try await store.seedAnswer(session, showing: [(file, title)], at: first ? .now.addingTimeInterval(-2 * 86_400) : nil, seq: first ? -1 : nil)[0]
    }
}
#endif

#if DEBUG
extension DebugScene {
    static func seedSchedules(_ store: CueStore, task: Card?) async throws {
        let daily = CueRepeat(.daily, hour: 8, minute: 0)!
        try await store.noteCueLine(
            String(localized: "汇总昨天各项目的进展，发到手机", table: "Demo"), source: .you, remindAt: daily.next(after: .now), repeats: daily)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
        try await store.noteCueLine(
            String(localized: "周会前提醒他要讲的三件事", table: "Demo"), source: .cue,
            remindAt: args.cueOpts.overdue ? .now.addingTimeInterval(-20 * 60) : Calendar.current.date(bySettingHour: 15, minute: 0, second: 0, of: tomorrow))
        guard let task else { return }
        let monthly = CueRepeat(.monthly(1), hour: 9, minute: 0)!
        let line = try await store.noteCueLine(
            String(localized: "查一遍域名哪些快到期，续上", table: "Demo"), source: .cue, remindAt: monthly.next(after: .now), repeats: monthly, task: task.id
        )
        let late: TimeInterval = 41 * 60
        let due = CueRepeat(.daily, hour: 9, minute: 0)!.next(after: .now.addingTimeInterval(-late - 86_400))
        try await store.recordCueRound(nil, startedAt: due.addingTimeInterval(late), answersYou: false, tools: nil, wake: .schedule([CueFire(line: line.id, due: due)]))
    }
}
#endif
