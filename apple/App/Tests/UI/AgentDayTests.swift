#if os(macOS)
import CueBridge
#endif
import CueStore
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct AgentDayTests {
    let app = TestApp()
    var store: CueStore { app.services.store }
    var settings: AppSettings { app.services.settings }
    var workspace: Workspace { Workspace(services: app.services) }

    private func item(_ sessionID: String) async throws -> SessionListItem {
        try #require(try await store.sessionPage(SessionQuery(limit: .max)).items.first { $0.state.sessionID == sessionID })
    }

    private func label(_ sessionID: String) async throws -> String { workspace.shown(try await item(sessionID)).label }

    private func note(_ item: SessionListItem) -> RowFacts.Note? {
        workspace.facts(item.state, shown: workspace.shown(item), end: nil, rename: item.rename, at: .always()).note
    }

    @discardableResult
    private func say(_ text: String, to sessionID: String) async throws -> DeliveryRequest {
        let state = try await item(sessionID).state
        return try await store.requestDelivery(text, to: SendTarget(kind: .piSession, name: state.title, ref: sessionID), on: state.hostID)
    }

    private func macAnswers(_ request: DeliveryRequest, host: String, _ outcome: DeliveryOutcome) async throws {
        let executor = DeliveryExecutor(store: store, hostID: host, onIssue: { Issue.record("执行器意外上报：\($0)") }) { _, _ in outcome }
        try await executor.start()
        _ = try await eventually(store, { try $0.deliveryRequest(request.id)?.isOpen }) { $0 == false }
        await executor.stop()
    }

    @Test func 一个会话一天里_新会话_有新回复_看过_草稿_发话() async throws {
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "atlas", state: .settled, title: "atlas")
        #expect(try await label("atlas") == "新开的会话")

        try await store.writeTranscript(SessionTranscript(sessionID: "atlas", messages: [], recap: Recap(lastPrompt: "跑一下测试", lastReply: "全部通过。共 214 个。")))
        let done = try await item("atlas")
        #expect(workspace.shown(done).label == "新回复")
        try await app.see(done.state)
        #expect(try await label("atlas") == "空闲")
        #expect(!done.state.isUnread(try await app.relaunch().store.sessionMarks()["atlas"], at: .now))

        settings.setReplyDraft(ComposerDraft(text: "改完再跑一遍\n顺便看看覆盖率"), for: done.state.id)
        #expect(note(done) == .draft)
        settings.setReplyDraft(ComposerDraft(text: "  \n"), for: done.state.id)
        #expect(note(done) == nil)

        try await say("看看 scheduler", to: "atlas")
        #expect(try await label("atlas") == "发送中")
        try await recorder.update(sessionID: "atlas", state: .thinking, title: "atlas")
        #expect(try await label("atlas") == "思考中")
        try await recorder.update(sessionID: "gamma", state: .tool, title: "gamma")
        try await say("改完再看看登录回调", to: "gamma")
        let busy = workspace.shown(try await item("gamma"))
        #expect(busy.label == "运行工具")
        #expect(busy.transit?.note == "你的话发送中")
    }

    #if os(macOS)
    @Test func 正在出字时列表与顶栏都写输出中() async throws {
        let ext = try await app.host.connect("atlas", cwd: "/work/atlas", busy: true)
        try await (app.runtimeRecorder(on: TestApp.hostID)).update(sessionID: "atlas", state: .thinking, title: "atlas")

        app.services.bridge.setDraft(ext.id, LiveDraft(text: "先看", since: .now))
        let row = try await item("atlas")
        #expect(workspace.shown(row).label == "输出中")
        #expect(workspace.shownOnPage(row.state, delivery: row.delivery).label == "输出中")

        app.services.bridge.setDraft(ext.id, nil)
        #expect(workspace.shown(row).label == "思考中")
    }
    #endif

    @Test func 没能送达留到看过为止_发给已结束的会话是正在唤醒_列在现在() async throws {
        let beta = try await app.runtimeRecorder(on: "mac-b")
        try await beta.update(sessionID: "beta", state: .settled, title: "beta")
        let lost = try await say("备份一下线上库", to: "beta")
        try await macAnswers(lost, host: "mac-b", .failed(.verbatim("Pi 已经退出")))
        await nextMillisecond()
        try await beta.update(sessionID: "beta", state: .thinking, title: "beta")
        try await beta.update(sessionID: "beta", state: .settled, title: "beta")
        #expect(try await label("beta") == "没能送达")
        try await app.see(try await item("beta").state)
        #expect(try await label("beta") != "没能送达")

        try await (app.runtimeRecorder(on: "mac-c")).update(sessionID: "gone", state: .ended, title: "gone")
        try await say("接着做", to: "gone")
        #expect(try await label("gone") == "正在唤醒")
        app.services.sessionFeed.apply(try await SessionFeed.Page.read(from: store), at: .always())
        #expect(workspace.openWork.contains { $0.sessionID == "gone" })
        let list = try await SessionListData.read(text: "", project: Project.defaultID, historyLimit: SessionListData.pageSize, at: .always(), from: store)
        #expect(list.now.contains { $0.state.sessionID == "gone" } && !list.historyRuns.flatMap(\.items).contains { $0.state.sessionID == "gone" })
    }

    /// 第八轮 2：对一条没有任务的已结束会话说话，Mac 不在线时看板上当场就有这件事、写正在唤醒；没送到写没能送达，卡还在。
    @Test func 对没任务的已结束会话说话_看板上当场有这件事_正在唤醒_没送到写没能送达() async throws {
        try await (app.runtimeRecorder(on: "mac-c")).update(sessionID: "gone", state: .ended, title: "gone")
        let said = try await say("接着做", to: "gone")
        func card() async throws -> TaskBoard.Item? {
            let board = try await TaskBoard.read(from: store)
            return try await store.sessionOwners(["gone"])["gone"].flatMap { board.item($0.task.id) }
        }
        let waking = try #require(try await card(), "看板上当场有这件事")
        #expect(waking.agent.map { workspace.shown($0).label } == "正在唤醒")

        try await macAnswers(said, host: "mac-c", .failed(.verbatim("Pi 已经退出")))
        let lost = try #require(try await card(), "没送到，卡还在")
        #expect(lost.id == waking.id && lost.agent.map { workspace.shown($0).label } == "没能送达")
    }

    /// 对没任务的已结束会话说一句没送到，点"重发"：先撤回那句（为它建的那件没用上，一起删：进回收站、不列），再照原样发一句，原样里带着
    /// 那件的编号。原来新的一句挂在已删掉的卡上、不再建任务，这件事从看板与侧栏上消失；现在带的卡已不在（回收站里的也算）就当没带，
    /// 新的一句再建一件。另一种先后："再说一次"（原请求保留，新的一句带着还在的那件），之后划掉没送到的那句：那件有新的一句指着，不删。
    /// `sameMoment`：App 的钟停住，撤回与再说落在同一毫秒（"重发"一个动作里两步挨着，系统时钟下约三分之一如此）。原来同一毫秒时新的一句
    /// 被当成事离开之前说的，不建那件，这件事又从看板上消失。
    @Test(arguments: ["重发", "再说一次后划掉"], [false, true])
    func 对没任务的已结束会话说话没送到_重发_看板上仍有这件事且只一件(path: String, sameMoment: Bool) async throws {
        let app = sameMoment ? TestApp(timing: ManualTiming().timing) : app
        let store = app.services.store, workspace = Workspace(services: app.services)
        try await (app.runtimeRecorder(on: "mac-c")).update(sessionID: "gone", state: .ended, title: "gone")
        let said = try await store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "gone", ref: "gone"), on: "mac-c")
        let executor = DeliveryExecutor(store: store, hostID: "mac-c", onIssue: { Issue.record("执行器意外上报：\($0)") }) { _, _ in
            .failed(.verbatim("Pi 已经退出"))
        }
        try await executor.start()
        _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.isOpen }) { $0 == false }
        await executor.stop()
        let failed = Said.request(try #require(try await store.deliveryRequest(said.id)))
        let session = try #require(try await store.sessionPage(SessionQuery(limit: .max)).items.first { $0.state.sessionID == "gone" })
        let box = app.services.settings.replyDraftBinding(for: session.state.id)
        if path == "重发" {
            await workspace.resend(failed, restoringInto: box).value
        } else {
            await workspace.sayAgain(failed, restoringInto: box).value
            try await app.services.withdraw(failed)
        }
        #expect(workspace.notice?.isError != true, "\(String(describing: workspace.notice))")

        let open = try await store.tasks(.todo, .inProgress).flatMap(\.tasks).filter { $0.piSessionID == "gone" }
        #expect(open.count == 1, "这条会话名下有 \(open.count) 件")
        let task = try #require(open.first)
        #expect(try await TaskBoard.read(from: store).item(task.id) != nil, "看板上有这件事")
        let again = try await store.deliveryRequests(toSession: "gone").filter { $0.id != said.id }
        #expect(again.map(\.cardID) == [task.id], "新的一句带着它")
        #expect(try await store.trashedCards().isEmpty, "回收站里不多出一件")
    }

    @Test func 改会话名_在路上是新名_没改成回到旧名并写没能改名_Pi改好以会话记录为准() async throws {
        let recorder = try await app.runtimeRecorder(on: "mac-d")
        try await recorder.update(sessionID: "delta", state: .settled, title: "delta")
        func title() async throws -> String {
            let item = try await item("delta")
            return item.sessionTitle(at: .always())
        }

        let request = try await app.services.rename(try await item("delta").state, to: "  排队调度\n")
        #expect(request.config == SessionConfig(name: "排队调度") && Chat.outgoing([request], messages: []).isEmpty)
        #expect(try await title() == "排队调度")
        #expect(try await item("delta").delivery == nil)

        try await macAnswers(request, host: "mac-d", .failed(.verbatim("Pi 已经退出")))
        let failed = try await item("delta")
        #expect(failed.sessionTitle(at: .always()) == "delta")
        #expect(note(failed) == .renameFailed)
        try await app.see(failed.state)
        #expect(note(failed) == nil)

        let again = try await app.services.rename(failed.state, to: "排队调度")
        try await macAnswers(again, host: "mac-d", .succeeded)
        await nextMillisecond()
        try await recorder.update(sessionID: "delta", state: .settled, title: "排队调度")
        #expect(try await title() == "排队调度")
        try await recorder.update(sessionID: "delta", state: .settled, title: "调度")
        #expect(try await title() == "调度")
    }

    @Test func 列表先后_等你回答_出错_工作中_空闲_已结束_可按项目与文字筛() async throws {
        let table = try await store.createProject(name: "圆桌", color: "#000000")
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "done", state: .ended, title: "done")
        try await recorder.update(sessionID: "idle", state: .settled, title: "idle")
        try await recorder.update(sessionID: "busy", state: .tool, detail: "bash", title: "busy", projectID: table.id)
        try await recorder.update(sessionID: "ask", state: .waitingForUser, detail: "要覆盖吗？", title: "ask")
        try await recorder.update(sessionID: "broken", state: .error, title: "broken")

        let all = try await SessionListData.read(text: "", historyLimit: SessionListData.pageSize, at: .always(), from: store)
        #expect(all.now.map(\.state.sessionID) == ["ask", "broken", "busy", "idle"])
        let home = try await SessionListData.read(text: "", project: Project.defaultID, historyLimit: SessionListData.pageSize, at: .always(), from: store)
        #expect(home.now.map(\.state.sessionID) == ["ask", "broken", "idle"] && home.ended.map(\.state.sessionID) == ["done"])
        let inTable = try await SessionListData.read(text: "", project: table.id, historyLimit: SessionListData.pageSize, at: .always(), from: store)
        #expect(inTable.now.map(\.state.sessionID) == ["busy"])
        let found = try await SessionListData.read(text: "bro", historyLimit: SessionListData.pageSize, at: .always(), from: store)
        #expect(found.now.map(\.state.sessionID) == ["broken"])
    }

    #if os(iOS)
    @Test func 结束会话_在路上不重复_没结束写原因_结束了进历史() async throws {
        try await (app.runtimeRecorder(on: "mac-a")).update(sessionID: "deploy", state: .waitingForUser, title: "deploy")
        let session = try await item("deploy").state
        let workspace = Workspace(services: app.services)
        func list() async throws -> SessionListData {
            try await SessionListData.read(text: "", project: Project.defaultID, historyLimit: SessionListData.pageSize, at: .always(), from: store)
        }

        await workspace.end(session)
        await workspace.end(session)
        let ends = try await store.deliveryRequests(toSession: "deploy").filter { $0.mode == .known(.end) }
        #expect(ends.count == 1)
        #expect(try await list().ends[session.id] == .sending)

        try await macAnswers(ends[0], host: "mac-a", .failed(.verbatim("会话没有按时结束，可能还在等你确认")))
        #expect(try await list().ends[session.id]?.failure == .reported("会话没有按时结束，可能还在等你确认"))

        await workspace.end(session)
        let retry = try #require(try await store.deliveryRequests(toSession: "deploy").last { $0.mode == .known(.end) })
        try await (app.runtimeRecorder(on: "mac-a")).update(sessionID: "deploy", state: .ended, title: "deploy")
        try await macAnswers(retry, host: "mac-a", .succeeded)
        let after = try await list()
        #expect(!after.now.map(\.id).contains(session.id) && after.ended.map(\.id).contains(session.id) && after.ends[session.id] == nil)
    }

    #endif
}
