#if DEBUG
import CueStore
import Foundation
import QuartzCore

/// `-CuePadFinishTour closed,open,many,asks`（配 `-CuePadDemo YES`）：按给的次序走一遍状态变化，三端同一份：
/// - closed：没开着时点完成；open：开着那条会话点完成；many：连点三件；
/// - asks：一条会话开工、停下来问他；seen：开着那条会话时它答完、又问；
/// - other：别处（Cue、别的设备）完成了一件；reopen：重新打开刚做完的那件。
/// 手机上先拉出侧栏，看得见卡收成一行。每一步的时刻（图层时钟，秒）写进 `-CuePadFinishLog <路径>`，一行一步。
extension DebugScene {
    static let finishNames = (0..<6).map { "finish-\($0)" }

    static func finishTourIfAsked(_ workspace: Workspace) async {
        guard let acts = args.driveOpts.finishTour?.split(separator: ",").map(String.init) else { return }
        await running("状态变化导览") { try await finishTour(workspace, acts) }
    }

    private static func finishTour(_ workspace: Workspace, _ acts: [String]) async throws {
        let services = workspace.services, store = services.store, recorder = demoRecorder(store)
        try await seedFinish(services)
        // 演示库里原来在等他的收起来：走的这几件都在第一屏
        for held in services.sessionFeed.board.held where !finishNames.contains(held.session.sessionID) {
            for ask in held.asks { try await recorder.end(sessionID: ask.id) }
            _ = try await store.archive(held.item.id)
        }
        services.settings.railOpenProjects = Set(try await store.projects().filter { $0.name == "Flow" }.map(\.id))
        func pause(_ seconds: Double) async { await Task.wait(for: .seconds(seconds)) }
        func waiting(_ session: String) -> TaskBoard.Held.Ask? { services.sessionFeed.board.held.flatMap(\.asks).first { $0.id == session } }
        func finish(_ session: String) async throws {
            guard let ask = waiting(session) else { return }
            note("press \(session)")
            try await workspace.finish(ask.agent)
            note("written \(session)")
        }
        func open(_ session: String) { workspace.openSession(SessionState.recordID(sessionID: session), sessionID: session) }
        func aside(_ shows: Bool) {
            #if os(iOS)
            if workspace.layout == .narrow { workspace.sidebarOpen = shows }
            #endif
        }
        await pause(7) // 等录屏开起来
        var names = finishNames[...]
        for act in acts {
            note("act \(act)")
            switch act {
            case "closed":
                aside(true)
                await pause(1.5)
                try await finish(names.removeFirst())
                await pause(2)
                aside(false)
            case "open":
                let name = names.removeFirst()
                open(name)
                await pause(2)
                try await finish(name)
                await pause(2)
            case "many":
                aside(true)
                await pause(1.5)
                for _ in 0..<3 {
                    try await finish(names.removeFirst())
                    await pause(0.28)
                }
                await pause(2)
                aside(false)
            case "asks":
                aside(true)
                await pause(1.5)
                try await run("tour", recorder, store)
                note("started tour")
                await pause(2)
                try await recorder.update(sessionID: "tour", state: .waitingForUser, detail: String(localized: "旧的回调地址一起删掉吗？", table: "Demo"), title: "tour")
                note("asked tour")
                await pause(2)
                aside(false)
            case "seen":
                try await run("tour", recorder, store)
                open("tour")
                await pause(2)
                try await recorder.update(sessionID: "tour", state: .waitingForUser, detail: String(localized: "旧的回调地址一起删掉吗？", table: "Demo"), title: "tour")
                note("asked tour")
                await pause(2)
            case "other":
                let name = names.removeFirst()
                if let task = try await store.sessionOwners([name])[name]?.task {
                    _ = try await store.finishTask(task.id, evidence: ["合并了"])
                    note("written \(name)")
                }
                await pause(2)
            case "reopen":
                if let task = services.sessionFeed.board.done.first?.task {
                    note("press reopen")
                    try await workspace.reopen(task.id)
                }
                await pause(2)
            default: break
            }
            await pause(0.5)
        }
        note("end")
    }

    static func note(_ what: String) {
        guard let log = args.driveOpts.finishLog else { return }
        let line = Data("\(CACurrentMediaTime()) \(what) · \(footprintMB()) MB\n".utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: log)
        }
    }

    private static func run(_ session: String, _ recorder: StateRecorder, _ store: CueStore) async throws {
        guard let flow = try await store.projects().first(where: { $0.name == "Flow" }) else { return }
        let task = try await store.createTask(String(localized: "登录回调改走统一网关", table: "Demo"), in: flow.id)
        await Task.wait(for: .seconds(0.6))
        try await recorder.update(sessionID: session, state: .thinking, detail: "bash · pnpm test", title: session, directory: "flow", projectID: flow.id, turnStartedAt: .now)
        try await store.linkCard(task.id, toSession: session)
    }

    /// 停下来等他的几条会话，各挂一件任务，带两句对话
    static func seedFinish(_ services: AppServices) async throws {
        // 录屏、测量的机器上有人在用：不从扬声器放
        services.settings.sounds = false
        let store = services.store, recorder = demoRecorder(store)
        let projects = try await store.projects()
        guard let flow = projects.first(where: { $0.name == "Flow" }) ?? projects.first else { return }
        let talks: [(task: String, prompt: String, said: String)] = [
            (String(localized: "导出 PNG 时保留透明背景", table: "Demo"), String(localized: "导出的 PNG 背景变白了，应该是透明的", table: "Demo"), String(localized: "修好了：导出时不再垫白底，半透明的边也对。", table: "Demo")),
            (String(localized: "撤销栈合并连续拖拽", table: "Demo"), String(localized: "一次拖拽撤销要按十几下，合成一步", table: "Demo"), String(localized: "合并好了：按下到松手算一步。你试一下手感，没问题就算完。", table: "Demo")),
            (String(localized: "节点吸附到网格", table: "Demo"), String(localized: "节点靠近网格线时吸过去", table: "Demo"), String(localized: "吸附好了：离网格线 6 点以内吸过去，按住 ⌘ 不吸。", table: "Demo")),
        ]
        for (index, name) in finishNames.enumerated() {
            let talk = talks[index % talks.count], since = Date.now.addingTimeInterval(-9 * 60 + Double(index)), began = since.addingTimeInterval(-240)
            let task = try await store.createTask(index < talks.count ? talk.task : "\(talk.task) 2", in: flow.id)
            try await recorder.update(sessionID: name, state: .thinking, title: name, directory: "flow", projectID: flow.id, times: SessionTimes(stateSince: began, busySince: began), turnStartedAt: began)
            try await store.linkCard(task.id, toSession: name)
            try await store.writeTranscript(SessionTranscript(sessionID: name, messages: [
                ChatMessage(sessionID: name, entryID: "u1", seq: 1, role: .user, text: talk.prompt, at: began),
                ChatMessage(sessionID: name, entryID: "p1", seq: 2, role: .pi, text: talk.said, at: since, roundStartedAt: began),
            ], recap: Recap(lastPrompt: talk.prompt, lastReply: talk.said, answeredAt: since)))
            try await recorder.update(sessionID: name, state: .settled, title: name, directory: "flow", projectID: flow.id, times: SessionTimes(stateSince: since, busySince: nil), turnStartedAt: began)
        }
    }
}
#endif
