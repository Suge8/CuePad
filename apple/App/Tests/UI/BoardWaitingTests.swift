import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries, .serialized)
struct BoardWaitingTests {
    @Test func 等人批准的时间不算恢复思考后没动静() async throws {
        let clock = ManualTiming()
        let app = TestApp(timing: clock.timing)
        let store = app.services.store
        let recorder = try await app.runtimeRecorder(on: TestApp.hostID, boot: "boot")
        try await recorder.update(sessionID: "build", state: .thinking, title: "打包")
        var tools = ChatMessage.Tools(steps: 1)
        tools.heardAt = clock.now
        try await store.writeTranscript(SessionTranscript(sessionID: "build", messages: [], recap: Recap(pendingPrompt: "打包", pendingTools: tools)))
        try await recorder.update(sessionID: "build", state: .waitingForUser, question: Question(promptID: "p1", kind: .confirm, text: "继续吗？"))
        clock.advance(.seconds(1500))
        try await store.recordMacPresence(host: TestApp.hostID, bootID: "boot") { true }
        try await recorder.update(sessionID: "build", state: .thinking, times: SessionTimes(stateSince: clock.now, busySince: clock.now))
        let board = try await TaskBoard.read(from: store)
        let agent = try #require(board.advancing.first?.agent)
        let shown = Workspace(services: app.services).shown(agent)
        #expect(shown.isRunning)
        #expect(shown.quietSince == nil)
    }
}

#if os(iOS)
import SwiftUI

extension BoardWaitingTests {
    private func ask(_ text: String, _ options: [String], by id: String, on recorder: StateRecorder) async throws {
        try await recorder.update(sessionID: id, state: .thinking, title: id)
        try await recorder.update(sessionID: id, state: .waitingForUser, question: Question(promptID: id, kind: .select, text: text, options: options))
        await nextMillisecond()
    }

    private func phone(_ app: TestApp) -> Workspace {
        let workspace = Workspace(services: app.services)
        workspace.setLayout(.narrow)
        return workspace
    }

    private func show(_ root: some View, of app: TestApp, in workspace: Workspace) async throws -> ShownWindow {
        app.services.sessionFeed.apply(try await SessionFeed.Page.read(from: app.services.store), at: .always())
        return try ShownWindow(root.panelHost().modifier(PaletteProvider()).environment(workspace).environment(app.services))
    }

    /// 点这一颗，回来的是那一问到此为止收到的答案。
    private func tap(_ label: String, asked id: String, in shown: ShownWindow, of workspace: Workspace) async throws -> [AnswerValue] {
        let services = workspace.services, session = try #require(try await services.store.sessionState(id))
        shown.button(label)?.accessibilityActivate()
        await services.sendOrder.enqueue(SendingTarget(session)) {}.value
        return try await services.store.deliveryRequests(toSession: id).compactMap(\.answer).map(\.value)
    }

    /// 那一刻刚露面、刚挪过的一颗，当场点下去不作数；停稳了照常能答。
    private func answersOnceSteady(_ label: String, asked id: String, in shown: ShownWindow, of workspace: Workspace, since moved: ContinuousClock.Instant) async throws {
        let answers = try await tap(label, asked: id, in: shown, of: workspace)
        guard moved.duration(to: .now) < Asking.settle else { try Test.cancel("机器太忙，点下去时已过了不认点按的那一会儿") }
        #expect(answers.isEmpty)
        await quietPeriod(.seconds(2))
        #expect(try await tap(label, asked: id, in: shown, of: workspace) == [.option(label)])
    }

    @Test func 当场确认必须保留命令通配符() async throws {
        let app = TestApp()
        try await ask("运行 rm -rf *backup* 吗？", ["允许", "拒绝"], by: "清理", on: app.runtimeRecorder(on: "mac-a"))
        let shown = try await show(BoardScreen(), of: app, in: phone(app))
        defer { shown.close() }
        try await eventually("看板显示清理请求") { await shown.shows("运行 rm") }
        #expect(shown.button("允许") != nil)
        #expect(await shown.shows("rm -rf *backup*"))
    }

    @Test func 已答后又收到一条消息不能在看板重复作答() async throws {
        let app = TestApp()
        let store = app.services.store
        try await ask("要覆盖吗？", ["覆盖", "另存"], by: "保存", on: app.runtimeRecorder(on: "mac-a"))
        let session = try #require(try await store.sessionState("保存"))
        _ = try await store.speak("", to: "保存", host: "mac-a", answering: "保存", picks: ["另存"])
        try await store.requestDelivery("顺便导出一份", to: session.target, on: "mac-a")
        let workspace = phone(app), shown = try await show(BoardScreen(), of: app, in: workspace)
        defer { shown.close() }
        try await eventually("看板显示问题") { await shown.shows("要覆盖吗？") }
        await quietPeriod(.seconds(1))
        #expect(try await tap("覆盖", asked: "保存", in: shown, of: workspace) == [.option("另存")])
    }

    @Test func 上一条走了顶上来的那条不认照着原处的一下() async throws {
        let app = TestApp()
        let store = app.services.store
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        for id in ["甲", "乙"] { try await ask("删除目录\(id)吗？", ["允许\(id)", "拒绝"], by: id, on: recorder) }
        let workspace = phone(app), shown = try await show(BoardScreen(), of: app, in: workspace)
        defer { shown.close() }
        try await eventually("两问都在") { shown.button("允许甲") != nil && shown.button("允许乙") != nil }
        await quietPeriod(.seconds(1))
        let spot = try #require(shown.button("允许甲")).accessibilityFrame
        try await recorder.update(sessionID: "甲", state: .thinking)
        let next = try await SessionFeed.Page.read(from: store)
        let left = ContinuousClock.now
        app.services.sessionFeed.apply(next, at: .always())
        try await eventually("乙顶到甲的位置上") { shown.button("允许乙")?.accessibilityFrame.intersects(spot) == true }
        try await answersOnceSteady("允许乙", asked: "乙", in: shown, of: workspace, since: left)
    }

    @Test func 别处来了新的一问不冻住停稳的这一问() async throws {
        let app = TestApp()
        let store = app.services.store
        let recorder = try await app.runtimeRecorder(on: "mac-a")
        try await ask("删除目录甲吗？", ["允许甲", "拒绝"], by: "甲", on: recorder)
        let workspace = phone(app), shown = try await show(BoardScreen(), of: app, in: workspace)
        defer { shown.close() }
        try await eventually("第一问露面") { shown.button("允许甲") != nil }
        await quietPeriod(.seconds(1))
        try await ask("删除目录乙吗？", ["允许乙", "拒绝"], by: "乙", on: recorder)
        app.services.sessionFeed.apply(try await SessionFeed.Page.read(from: store), at: .always())
        try await eventually("第二问露面") { shown.button("允许乙") != nil }
        #expect(try await tap("允许甲", asked: "甲", in: shown, of: workspace) == [.option("允许甲")])
    }

    @Test func 连点的第二下不作数() async throws {
        let app = TestApp()
        try await ask("删除目录吗？", ["允许删除", "拒绝"], by: "清理", on: app.runtimeRecorder(on: "mac-a"))
        let workspace = phone(app), shown = try await show(BoardScreen(), of: app, in: workspace)
        defer { shown.close() }
        try await eventually("问题露面") { shown.button("允许删除") != nil }
        await quietPeriod(.seconds(1))
        workspace.pressed(at: .zero, count: 2)
        #expect(try await tap("允许删除", asked: "清理", in: shown, of: workspace).isEmpty)
        workspace.pressed(at: .zero, count: 1)
        #expect(try await tap("允许删除", asked: "清理", in: shown, of: workspace) == [.option("允许删除")])
    }

    @Test func 看板刚露出来时不认点按() async throws {
        let app = TestApp()
        try await ask("删除目录吗？", ["允许删除", "拒绝"], by: "清理", on: app.runtimeRecorder(on: "mac-a"))
        let workspace = phone(app)
        workspace.turn(to: .projects)
        workspace.prewarmed = true
        let shown = try await show(NarrowRoot(), of: app, in: workspace)
        defer { shown.close() }
        await quietPeriod(.seconds(1))
        try #require(shown.button("允许删除") == nil)
        let turned = ContinuousClock.now
        workspace.turn(to: .progress)
        try await eventually("预热好的那一页露出来") { shown.button("允许删除") != nil }
        try await answersOnceSteady("允许删除", asked: "清理", in: shown, of: workspace, since: turned)
    }

    @Test func 盖着的一层撤走时不认点按() async throws {
        let app = TestApp()
        try await ask("删除目录吗？", ["允许删除", "拒绝"], by: "清理", on: app.runtimeRecorder(on: "mac-a"))
        let workspace = phone(app)
        workspace.turn(to: .progress)
        workspace.cueDrawer = true  // 宽屏时开着的抽屉，切成窄屏后没了，开关还留着
        workspace.sidebarOpen = true
        let shown = try await show(NarrowRoot(), of: app, in: workspace)
        defer { shown.close() }
        await quietPeriod(.seconds(1))
        try #require(shown.button("允许删除") == nil)
        let uncovered = ContinuousClock.now
        workspace.sidebarOpen = false
        try await eventually("侧栏撤开") { shown.button("允许删除") != nil }
        try await answersOnceSteady("允许删除", asked: "清理", in: shown, of: workspace, since: uncovered)
    }
}
#endif
