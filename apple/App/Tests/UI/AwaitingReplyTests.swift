import CueStore
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct AwaitingReplyTests {
    let rig = TestApp()
    var store: CueStore { rig.services.store }

    @Test func 出错留给你回后再说一句_看板当场回到进行中_点卡进卡上的会话() async throws {
        let workspace = Workspace(services: rig.services)
        _ = try await store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        try await store.recordMacPresence(host: "mac-cue") { true }
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        try await recorder.update(
            sessionID: "billing", state: .error, detail: "connection refused", title: "billing",
            times: SessionTimes(stateSince: .now.addingTimeInterval(-600), busySince: nil))
        let parent = try await store.createTask("导入旧数据")
        _ = try await store.createTask("先读一遍", under: parent.id)
        let second = try await store.createTask("再导进去", under: parent.id)
        try await store.bindSession("billing", to: second.id)
        _ = try await store.leaveToYou("billing")
        let idle = try await store.createTask("还没开始的")

        var board = try await TaskBoard.read(from: store)
        #expect(board.held.map(\.session.sessionID) == ["billing"] && board.held.first?.item.id == parent.id)
        #expect(board.held.first?.item.agent?.state.sessionID == "billing")

        let session = try #require(board.held.first?.item.agent?.state)
        let box = rig.services.settings.replyDraftBinding(for: session.id)
        box.wrappedValue = ComposerDraft(text: "网络好了，接着做")
        await workspace.speak(to: .session(session, mode: .send), from: box) { $0.text }.value

        board = try await TaskBoard.read(from: store)
        #expect(board.held.isEmpty && board.count(.waiting) == 0)
        let work = try #require(board.advancing.first { $0.item.id == parent.id })
        var pulse = workspace.pulse(of: work.agent)
        #expect(pulse.tier == .running && pulse.word == nil)

        try await recorder.update(sessionID: "billing", state: .thinking, times: SessionTimes(stateSince: .now, busySince: .now))
        board = try await TaskBoard.read(from: store)
        pulse = workspace.pulse(of: try #require(board.advancing.first { $0.item.id == parent.id }).agent)
        #expect(pulse.shown?.status == .working(.thinking))

        let item = try #require(board.advancing.first { $0.item.id == parent.id }?.item)
        workspace.enter(item.task, session: item.agent?.state)
        #expect(workspace.shownSessions.map(\.sessionID) == ["billing"] && workspace.openTask == nil)
        let todo = try #require(board.todo.first { $0.id == idle.id })
        workspace.enter(todo.task, session: todo.agent?.state)
        #expect(workspace.openTask?.task == idle.id)
    }

    /// 停下来没人接着做的，不论停成什么样，都在「等你」：没启用 Cue 时停下的都归他，叫停的也是。
    @Test(arguments: [WorkState.settled, .error, .interrupted]) func 没启用Cue_停下来的在等你(state: WorkState) async throws {
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "billing", state: .thinking, title: "billing", turnStartedAt: .now)
        let task = try await store.createTask("导入旧数据")
        try await store.bindSession("billing", to: task.id)
        #expect(try await TaskBoard.read(from: store).advancing.map(\.item.id) == [task.id])

        try await recorder.update(sessionID: "billing", state: state)
        try await store.writeTranscript(SessionTranscript(sessionID: "billing", messages: [], recap: Recap(lastPrompt: "导入", lastReply: "导好了", answeredAt: .now)))
        let board = try await TaskBoard.read(from: store)
        #expect(board.held.map(\.item.id) == [task.id])

        let drop = try #require(board.drop(.task(task.id), into: .todo, at: nil), "收得回待办")
        Workspace(services: rig.services).drop(drop)
        try await eventually("收回待办") {
            let board = try await TaskBoard.read(from: store)
            return board.held.isEmpty && board.todo.map(\.id) == [task.id]
        }
    }

    /// 他的话没送到，会话停在原处：看过也还在等你，重发了才走。
    @Test(arguments: [WorkState.settled, .ended]) func 话没送到_会话停在原处_一直等你到重发为止(state: WorkState) async throws {
        try await handedToCue(state)
        try await say(.failed(.verbatim("Pi 已经退出")))
        let held = try #require(try await TaskBoard.read(from: store).held.first)
        try await rig.see(held.session)
        let labels = try await TaskBoard.read(from: store).held.map { Workspace(services: rig.services).shown($0.agent).label }
        #expect(labels == ["未送达"], "看过还没管，仍停在原处")

        try await say(.succeeded)
        #expect(try await TaskBoard.read(from: store).held.isEmpty)
    }

    @Test func 早先一句没送到_后来又说的做完了_等你看过为止() async throws {
        let recorder = try await handedToCue(.settled)
        try await say(.failed(.verbatim("Pi 已经退出")))
        try await say(.succeeded)
        await nextMillisecond()
        try await recorder.update(sessionID: "billing", state: .thinking)
        #expect(try await TaskBoard.read(from: store).held.isEmpty, "在做着")
        try await recorder.update(sessionID: "billing", state: .settled)
        let held = try #require(try await TaskBoard.read(from: store).held.first)
        try await rig.see(held.session)
        #expect(try await TaskBoard.read(from: store).held.isEmpty)
    }

    /// 归 Cue 全权管的一条会话，停在 `state`，手上有一件事。
    @discardableResult
    private func handedToCue(_ state: WorkState) async throws -> StateRecorder {
        _ = try await store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        try await store.recordMacPresence(host: "mac-cue") { true }
        let recorder = try await rig.runtimeRecorder(on: "mac-a")
        try await recorder.update(sessionID: "billing", state: state, title: "billing")
        try await store.bindSession("billing", to: try await store.createTask("导入旧数据").id)
        try await store.setTier(.full, of: "billing")
        #expect(try await TaskBoard.read(from: store).held.isEmpty, "归 Cue 管，不用他")
        return recorder
    }

    private func say(_ outcome: DeliveryOutcome) async throws {
        await nextMillisecond()
        let said = try await store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "billing", ref: "billing"), on: "mac-a")
        let executor = DeliveryExecutor(store: store, hostID: "mac-a", onIssue: { Issue.record("执行器意外上报：\($0)") }) { _, _ in outcome }
        try await executor.start()
        _ = try await eventually(store, { try $0.deliveryRequest(said.id)?.isOpen }) { $0 == false }
        await executor.stop()
    }
}
