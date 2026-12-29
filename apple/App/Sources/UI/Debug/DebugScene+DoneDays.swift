#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    static func seedDoneDays(_ store: CueStore) async {
        guard let today = args.layoutOpts.doneDays.flatMap({ Int($0) }) else { return }
        await running("两周里做完的演示任务") { try await doneDays(store, today: today) }
    }

    /// 从昨天往前数，每天几件
    private static let counts = [8, 11, 10, 5, 0, 1, 2, 0, 0, 0, 0, 2, 0]

    private static func doneDays(_ store: CueStore, today first: Int) async throws {
        let works: [(title: String, evidence: [String], shot: (() -> Data)?, agent: AgentKind)] = [
            (String(localized: "会话滚动与气泡变丝滑", table: "Demo"), [String(localized: "来新消息，正在看的不动", table: "Demo"), String(localized: "点开一块也不跳", table: "Demo")], { screenshotPNG() ?? widePNG() }, .pi),
            (String(localized: "重做进展看板", table: "Demo"), [String(localized: "每件事写出做到哪了", table: "Demo")], widePNG, .claudeCode),
            (String(localized: "同步不再误报", table: "Demo"), [String(localized: "换版本后不再误报「记录未同步」", table: "Demo")], nil, .pi),
            (String(localized: "首页手机图", table: "Demo"), [String(localized: "换成今天的界面", table: "Demo")], { phonePNG(covered: false) }, .codex),
            (String(localized: "官网换新截图", table: "Demo"), [String(localized: "三端截图都换成新界面", table: "Demo")], appShotPNG, .claudeCode),
            (String(localized: "重连测试跑通", table: "Demo"), [String(localized: "断开 5 分钟内都接得回", table: "Demo")], nil, .codex),
            (String(localized: "预发核对发言顺序", table: "Demo"), [String(localized: "按加入时间排，重连不乱", table: "Demo")], stagingOrderPNG, .pi),
            (String(localized: "更新 README", table: "Demo"), [], nil, .pi),
        ]
        let projects = try await store.projects().map(\.id)
        let calendar = Calendar.current, now = Date.now, today = calendar.startOfDay(for: now)
        let folder = FileManager.default.temporaryDirectory.appending(path: "cuepad-demo-done", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recorder = demoRecorder(store)
        var times: [UUID: Date] = [:], index = 0
        for (back, count) in ([first] + counts).enumerated() {
            for turn in 0..<count {
                let work = works[index % works.count], session = "done-\(index)"
                let task = try await store.createTask(work.title, in: projects[index * 5 % projects.count])
                _ = try await recorder.update(sessionID: session, state: .settled, title: work.title, agent: work.agent)
                try await store.linkCard(task.id, toSession: session)
                var shots: [CueShot] = []
                if let shot = work.shot {
                    let file = folder.appending(path: "\(index).png")
                    try (shot() + Data("\(index)".utf8)).write(to: file)
                    shots = try await store.addPreviews([(file, work.title)], sessionID: session).map { CueShot(preview: $0.preview.id, look: work.title) }
                }
                _ = try await store.finishTask(task.id, evidence: work.evidence, shots: shots)
                let end = back == 0 ? now : calendar.date(byAdding: .day, value: 1 - back, to: today)!
                let start = calendar.date(byAdding: .day, value: -back, to: today)!
                times[task.id] = end.addingTimeInterval(-end.timeIntervalSince(start) * Double(turn + 1) / Double(count + 1))
                index += 1
            }
        }
        try await store.seedDone(times)
    }
}
#endif
