#if os(macOS)
import CueAgent
import CueStore
import CueTestSupport
@testable import CueBridge
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SessionTaskTests {
    let rig = TestApp()
    var services: AppServices { rig.services }
    var store: CueStore { services.store }

    @Test func 不经任务开的会话_一干活就有没起名的任务_Cue看得到能说话_为它建任务时并进去() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        try await store.setDirectory("/work/x", for: project.id)
        try await enableCue()
        try services.reconcileLaunch()
        var session = CueBridge.Session(
            id: "s1.100", sessionID: "s1", agent: .pi, sessionFile: URL(filePath: "/tmp/never-\(UUID().uuidString).jsonl"), pid: 100,
            cwd: URL(filePath: "/work/x", directoryHint: .isDirectory), 
            state: .thinking, stateSince: .now)
        session.name = "修登录"
        try await bridge(.appeared(session))
        session.state = .settled
        try await bridge(.stateChanged(session, from: .thinking))

        let own = try #require(try await store.sessionOwners(["s1"])["s1"]?.task)
        #expect(own.heading.isEmpty && own.projectID == project.id)
        let empty = try await TaskBoard.read(from: store)
        #expect(empty.todo.isEmpty && empty.advancing.map(\.id) == [.task(own.id)])
        let envelope = CueEnvelope.render(try await CueEnvelope.read(
            from: store, wake: .idle, changes: [], now: .now, host: TestApp.hostID, language: "中文", retrying: nil, related: []))
        #expect(envelope.contains("在做 1 件：\n- 修登录（\(own.id.shortID)）"), "没起名的任务写会话的名字")

        let cue = CueTools(store: store, wait: 0)
        let said = try #require(await cue.call("task", ["action": "say", "session": "修登录", "text": "补上登录的测试"]))
        #expect(!said.isError && said.text.contains("会话「修登录」"))
        // 有的模型把没用到的参数填成空值、把会话的编号写进 task：照样送到
        let filled = try #require(await cue.call("task", ["action": "say", "task": "", "session": "修登录", "model": "", "effort": "", "text": "再跑一遍"]))
        #expect(!filled.isError, "\(filled.text)")
        let swapped = try #require(await cue.call("task", ["action": "say", "task": "s1", "text": "跑完告诉我"]))
        #expect(!swapped.isError, "\(swapped.text)")
        #expect(try await store.deliveryRequests(toSession: "s1").map(\.content) == ["补上登录的测试", "再跑一遍", "跑完告诉我"])

        let added = try #require(await cue.call("task", ["action": "add", "title": "修好登录", "session": "s1"]))
        #expect(!added.isError)
        let row = try #require(try await TaskBoard.read(from: store).advancing.first?.item)
        #expect(row.task.title == "修好登录" && row.project?.id == project.id && row.task.piSessionID == "s1")
        #expect(try await store.card(own.id)?.deletedAt != nil, "没起名的那件并进了新任务")
        #expect(try await !store.trashedCards().contains { $0.id == own.id }, "不是他删的：回收站不列")
        #expect(try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks).count == 1)
    }

    /// 事做完、它排上随任务休眠之后他对它说话，这句话写下时 Mac 还没领走那条休眠：这句话重开那件，休眠当场作罢。
    /// Mac 先领走的那种先后（休眠已在做，这句被明确拒掉、字退回框里）由 `TaskFlowTests` 的「自动结束已受理但尚未交出」守着；
    /// 执行器先跑着时两种先后看谁先写下，所以这里等他的话写下再起执行器。
    @Test func 对已完成任务的会话说话_你的话让它回到进行中_Cue的话不改() async throws {
        try await enableCue()
        let task = try await store.createTask("修登录")
        let recorder = StateRecorder(store: store, hostID: services.hostID)
        try await recorder.update(sessionID: "s1", state: .settled, title: "修登录")
        let workspace = Workspace(services: services)
        try await store.bindSession("s1", to: task.id)
        try await workspace.complete(task.id)
        #expect(try await store.card(task.id)?.status == .done)
        #expect(try await store.deliveryRequests(toSession: "s1").map(\.mode) == [.known(.end)], "事做完了，它排上随任务休眠")

        try await reply("登录后还是白屏", to: "s1", in: workspace)
        let requests = try await store.deliveryRequests(toSession: "s1")
        #expect(requests.map(\.mode) == [.known(.send)], "他的话重开那件，休眠作罢：\(requests.map(\.mode))")
        let sent = try #require(requests.last)
        #expect(try await store.card(task.id)?.status == .inProgress)
        let executor = DeliveryExecutor(store: store, hostID: services.hostID, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
        try await executor.start()
        defer { await executor.stop() }
        #expect(try await store.outcome(of: sent).status == .known(.succeeded))

        let question = Question(promptID: "p1", kind: .select, text: "旧数据怎么办？", options: ["覆盖", "跳过"])
        try await recorder.update(sessionID: "s1", state: .waitingForUser, question: question)
        _ = try await store.requestAnswer(Answer(promptID: "p1", value: .option("跳过"), question: question.text), to: try #require(try await store.sessionState("s1")).target, on: services.hostID)
        #expect(try await store.deliveryRequests(toSession: "s1").last?.answer == Answer(promptID: "p1", value: .option("跳过"), question: question.text))
        try await workspace.complete(task.id)

        let cue = CueTools(store: store, wait: 0)
        try await store.setTier(.full, of: "s1")
        let answered = try #require(await cue.call("task", ["action": "say", "task": task.id.uuidString, "question": question.tag ?? "", "text": "覆盖"]))
        #expect(!answered.isError && answered.text.contains("回答"))
        let answer = try #require(try await store.deliveryRequests(toSession: "s1").last)
        #expect(answer.answer == Answer(promptID: "p1", value: .option("覆盖"), question: question.text))
        #expect(try await store.outcome(of: answer).status == .known(.succeeded))
        #expect(try await store.card(task.id)?.status == .done)

        let reopened = try #require(await cue.call("task", ["action": "edit", "task": task.id.uuidString, "reopen": true]))
        #expect(!reopened.isError)
        #expect(try await store.card(task.id)?.status == .todo)
        let again = try #require(await cue.call("task", ["action": "edit", "task": task.id.uuidString, "reopen": true]))
        #expect(again.isError)

        try await workspace.complete(task.id)
        _ = try await store.createTask("补测试", under: task.id)
        #expect(try await store.card(task.id)?.status == .todo)
    }

    @Test func 已完成的事的会话还活着_算在做_Cue在它上面另建任务() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        try await store.setDirectory("/work/x", for: project.id)
        try await enableCue()
        let old = try await store.createTask("修登录", in: project.id)
        let recorder = StateRecorder(store: store, hostID: services.hostID)
        try await recorder.update(sessionID: "s1", state: .settled, title: "修登录", projectID: project.id)
        let workspace = Workspace(services: services)
        try await store.bindSession("s1", to: old.id)
        try await store.setTier(.full, of: "s1")
        let mark = try await store.lastWrite()
        try await recorder.update(sessionID: "s1", state: .thinking, turnStartedAt: .now)
        try await store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [], recap: Recap(lastPrompt: "修登录", lastReply: "修好了", answeredAt: .now)))
        try await recorder.update(sessionID: "s1", state: .settled)
        #expect(try await store.cueChanges(after: CueMarks(mark)).changes.filter { $0.kind == .settled }.map(\.task?.id) == [old.id])
        try await workspace.complete(old.id)
        #expect(try await store.cueChanges(after: CueMarks(mark)).changes.isEmpty, "收了的事不再叫醒 Cue")

        #expect(try await store.cueBoard().tasks.isEmpty, "随完成的事收起")
        let later = try #require(try await store.card(old.id)?.completedAt).addingTimeInterval(1)
        try await recorder.update(sessionID: "s1", state: .thinking, times: SessionTimes(stateSince: later, busySince: later))
        try await recorder.update(sessionID: "s1", state: .settled, times: SessionTimes(stateSince: later.addingTimeInterval(1), busySince: nil))
        #expect(try await store.cueBoard().tasks.isEmpty, "Cue 叫醒问一句不算重开，不回看板")
        let stepped = try await store.createTask("加语言参数", in: project.id)
        let first = try await store.createTask("加 --lang", under: stepped.id)
        let second = try await store.createTask("写 README", under: stepped.id)
        try await recorder.update(sessionID: "s2", state: .settled, title: "加 --lang", projectID: project.id)
        try await store.bindSession("s2", to: first.id)
        try await workspace.complete(first.id)
        try await workspace.complete(second.id)
        try await workspace.complete(stepped.id)
        let cue = CueTools(store: store, wait: 0)
        let peek = try #require(await cue.call("task", ["action": "peek"]))
        #expect(peek.text.contains("最近完成的") && peek.text.contains("- 修登录（\(old.id.shortID)） · 会话（s1） · 全权 · 空闲"))
        #expect(peek.text.contains("- 加语言参数（\(stepped.id.shortID)） · 会话（s2） · 他自己来 · 空闲"))

        let added = try #require(await cue.call("task", ["action": "add", "title": "补注册页", "session": "s1"]))
        #expect(!added.isError)
        let fresh = try #require(try await TaskBoard.read(from: store).advancing.first?.item.task)
        #expect(fresh.title == "补注册页" && fresh.piSessionID == "s1")
        let kept = try #require(try await store.card(old.id))
        #expect(kept.status == .done && kept.piSessionID == "s1")
        let taken = try #require(await cue.call("task", ["action": "add", "title": "再补一处", "session": "s1"]))
        #expect(taken.isError && taken.text.contains("正在做「补注册页」"))
    }

    @Test func 不再用的会话_Cue收得掉_在用的不收() async throws {
        try await enableCue()
        let task = try await store.createTask("修登录")
        let recorder = StateRecorder(store: store, hostID: services.hostID)
        try await recorder.update(sessionID: "s2", state: .thinking, title: "随便问问", hosted: true, agent: .pi)
        try await recorder.update(sessionID: "s2", state: .settled, title: "随便问问", hosted: true, agent: .pi)
        let workspace = Workspace(services: services)
        try await rig.offersPi()
        workspace.handOff(task.id, to: .fresh)
        let launch = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil })
        try await recorder.update(sessionID: "s1", state: .settled, title: "修登录", launchToken: launch.launch?.token, hosted: true, agent: .pi)
        let executor = DeliveryExecutor(store: store, hostID: services.hostID, onIssue: { Issue.record("\($0)") }) { request, _ in
            if request.mode == .known(.end), let id = request.target.ref { _ = try? await recorder.update(sessionID: id, state: .ended) }
            return .succeeded
        }
        try await executor.start()
        defer { await executor.stop() }
        let cue = CueTools(store: store, wait: 5)
        func ended(_ id: String) async throws -> Bool {
            let end = try #require(try await store.deliveryRequests(toSession: id).last { $0.mode == .known(.end) })
            #expect(try await store.outcome(of: end).status == .known(.succeeded))
            return try await store.sessionItems(sessionIDs: [id])[id]?.state.state == .known(.ended)
        }

        let busy = try #require(await cue.call("task", ["action": "done", "session": "s1"]))
        #expect(busy.isError && busy.text.contains("还在用"))
        #expect(try await store.deliveryRequests(toSession: "s1").isEmpty)

        let done = try #require(await cue.call("task", ["action": "done", "task": task.id.uuidString, "evidence": ["登录不再白屏"]]))
        #expect(done.text.contains("1 个会话随它休眠"))
        #expect(try await ended("s1"))

        let said = try #require(await cue.call("task", ["action": "say", "task": task.id.uuidString, "text": "白屏的根因是什么？"]))
        #expect(!said.isError)
        let later = try #require(try await store.card(task.id)?.completedAt).addingTimeInterval(1)
        try await recorder.update(sessionID: "s1", state: .thinking, times: SessionTimes(stateSince: later, busySince: later))
        try await recorder.update(sessionID: "s1", state: .settled, times: SessionTimes(stateSince: later.addingTimeInterval(1), busySince: nil))

        #expect(try await ended("s1"), "Cue 叫醒做完的事的会话问一句，答完宿主就让它随任务休眠，不靠 Cue 再 done")
        let again = try #require(await cue.call("task", ["action": "done", "task": task.id.uuidString]))
        #expect(!again.isError && again.text.contains("早已完成"))
        #expect(try await store.cueMessages().count(where: { $0.taskID == task.id }) == 1)

        let own = try #require(try await store.sessionOwners(["s2"])["s2"]?.task)
        let inUse = try #require(await cue.call("task", ["action": "done", "session": "随便问问"]))
        #expect(inUse.isError && inUse.text.contains("还在用"), "它有自己的任务：会话随那件事收尾")
        let closed = try #require(await cue.call("task", ["action": "done", "task": own.id.uuidString, "evidence": ["问完了"]]))
        #expect(!closed.isError && closed.text.contains("1 个会话随它休眠"))
        #expect(try await ended("s2"))
    }

    @Test func 叶子开新会话又改绑_换下来的会话留在原叶子下_再做别的事时近况与交给新会话只认那件() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        try await store.setDirectory("/work/x", for: project.id)
        try services.reconcileLaunch()
        try await rig.offersPi()
        let leaf = try await store.createTask("修登录", in: project.id)
        let workspace = Workspace(services: services)
        let recorder = StateRecorder(store: store, hostID: services.hostID)

        var used: Set<String> = []
        for session in ["s1", "s2"] {
            workspace.handOff(leaf.id, to: .fresh)
            let launch = try await eventually(store, { [used] in
                try $0.deliveryRequests().compactMap(\.launch).first { !used.contains($0.token) }
            }) { $0 != nil }
            let token = try #require(launch).token
            used.insert(token)
            try await recorder.update(sessionID: session, state: .settled, title: "修登录", projectID: project.id, launchToken: token)
            _ = try await eventually(store, { try $0.card(leaf.id)?.piSessionID }) { $0 == session }
            try await eventually("这一次新建收了尾，才能再开一条") { workspace.sessionLaunching(.card(leaf.id)).launch == nil }
        }
        try await recorder.update(sessionID: "s3", state: .settled, title: "修登录", projectID: project.id)
        try await store.bindSession("s3", to: leaf.id)

        #expect(try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks).map(\.id) == [leaf.id])
        #expect(try await store.archived().isEmpty)
        #expect(try await store.card(leaf.id)?.piSessionID == "s3")
        for old in ["s1", "s2"] {
            #expect(try await store.tasks(usedBy: old).map(\.task.id) == [leaf.id])
        }

        let next = try await store.createTask("改文案", in: project.id)
        try await store.bindSession("s2", to: next.id)
        let peek = try #require(await CueTools(store: store, wait: 0).call("task", ["action": "peek", "session": "s2"]))
        #expect(peek.text.split(separator: "\n").first { $0.hasPrefix("绑着：") } == "绑着：「改文案」（\(next.id.shortID)）进行中")
        workspace.handOver(try #require(try await store.sessionState("s2")))
        #expect(workspace.newSession?.draft.attachments.map(\.card) == [next.id], "带上它此刻做的那件，不把修登录从 s3 手里拿走")
    }

    /// 任务先由 s1 做、后来交给了 s2，s2 正在跑。
    @Test(arguments: ["s1", "s2"]) func 会话页标题菜单里点完成_在跑的先问一句_已交给别的会话的那件不动(sessionID: String) async throws {
        let recorder = try await rig.runtimeRecorder(on: services.hostID)
        let task = try await store.createTask("修登录")
        for session in ["s1", "s2"] {
            try await recorder.update(sessionID: session, state: .settled, title: session, hosted: true)
            try await store.bindSession(session, to: task.id)
        }
        try await recorder.update(sessionID: "s2", state: .thinking)
        let workspace = Workspace(services: services)
        let item = try #require(try await store.sessionItems(sessionIDs: [sessionID])[sessionID])
        let link = try store.snapshot { try SessionTaskLink.read(sessionID: sessionID, project: nil, from: $0) }.value
        let menu = NSHostingMenu(rootView: SessionMenuItems(session: item.state, place: nil, task: link, pin: item.task)
            .environment(workspace).environment(services))
        menu.update()
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title.hasPrefix("完成") }))

        try await eventually("点下去有了结果") {
            let ended = try await store.deliveryRequests(toSession: sessionID).contains { $0.end == .explicit }
            let done = try await store.card(task.id)?.status == .done
            return workspace.sessionAsk != nil || ended || done
        }
        #expect(try await store.card(task.id)?.status == .inProgress)
        #expect(try await store.deliveryRequests(toSession: "s2").isEmpty, "没问就停掉了 s2 正在跑的一轮")
        #expect((workspace.sessionAsk != nil) == (sessionID == "s2"), "s1 手上没事：只让它自己休眠")
    }

    func reply(_ text: String, to sessionID: String, in workspace: Workspace) async throws {
        let session = try #require(try await store.sessionItems(sessionIDs: [sessionID])[sessionID]?.state)
        let box = services.settings.replyDraftBinding(for: session.id)
        box.wrappedValue = ComposerDraft(text: text)
        await workspace.speak(to: .session(session, mode: .send), from: box) { $0.text }.value
    }

    func enableCue() async throws {
        let host = services.hostID
        try await store.recordMacPresence(host: host) { true }
        try await store.updateCueProfile {
            $0.hostID = host
            $0.enabledAt = .now
        }
    }

    func bridge(_ change: SessionChange) async throws {
        try await services.consumeSessionChanges(AsyncStream { continuation in
            continuation.yield(change)
            continuation.finish()
        })
    }
}
#endif
