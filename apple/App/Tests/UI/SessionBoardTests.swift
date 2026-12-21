import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SessionBoardTests {
    static let mac = "mac-a"
    #if os(macOS)
    let rig = TestApp(host: SessionBoardTests.mac)
    #else
    let rig = TestApp()
    #endif
    var services: AppServices { rig.services }
    var store: CueStore { services.store }

    private func session(
        _ id: String, title: String
    ) async throws -> SessionState {
        let recorder = try await rig.runtimeRecorder(on: Self.mac)
        #if os(macOS)
        let process = SessionProcess.running(pid: getpid())
        #else
        let process = SessionProcess(pid: 1, startedAt: 1)
        #endif
        try await recorder.update(sessionID: id, state: .thinking, title: title, hosted: true, process: process)
        try await recorder.update(sessionID: id, state: .settled, title: title, hosted: true, process: process)
        return try #require(try await store.sessionItems(sessionIDs: [id])[id]?.state)
    }

    private func moves(_ sessionID: String, after task: UUID, by seconds: TimeInterval = 1) async throws {
        let done = try #require(try await store.card(task)?.completedAt)
        let at = done.addingTimeInterval(seconds)
        try await rig.runtimeRecorder(on: Self.mac).update(sessionID: sessionID, state: .thinking, times: SessionTimes(stateSince: at, busySince: at))
    }

    private func macAnswersEnds(slept: Bool = true) async throws {
        let recorder = try await rig.runtimeRecorder(on: Self.mac)
        let executor = DeliveryExecutor(store: store, hostID: Self.mac, onIssue: { Issue.record("执行器意外上报：\($0)") }) { request, _ in
            guard request.mode == .known(.end), let ref = request.target.ref else { return .succeeded }
            guard slept else { return .failed(.verbatim("会话没有按时结束")) }
            do { try await recorder.end(sessionID: ref, confirming: request.coveredEndRequests) } catch { return .failed(ShownText(error)) }
            return .succeeded
        }
        try await executor.start()
        _ = try await eventually(store, { try $0.deliveryRequests().contains(where: \.isEnding) }) { !$0 }
        await executor.stop()
    }

    private func tasks() async throws -> [Card] { try await store.tasks(.todo, .inProgress, .done).flatMap(\.tasks) }

    private func names(_ task: UUID, _ sessionID: String) async throws -> [String] {
        let board = try await TaskBoard.read(from: store)
        let item = try #require(board.item(task))
        let row = try #require(try await store.sessionItems(sessionIDs: [sessionID])[sessionID])
        return [item.task.name(step: item.leaf, session: item.agent?.sessionTitle(at: services.speech)).title, row.name(at: services.speech).title]
    }

    /// 休眠由会话的宿主 Mac 判：Mac 上这台就是宿主，当场请；手机上是那台 Mac 收到卡的变化后请（`runtimeRecorder` 代它写）。
    private func expectSleeping(_ sessions: Set<String>) async throws {
        try await eventually("宿主请这几条随任务休眠：\(sessions.sorted())") {
            Set(try await store.deliveryRequests().filter { $0.mode == .known(.end) }.compactMap(\.target.ref)) == sessions
        }
    }

    /// 会话标题跟任务名由宿主对齐：Mac 上这台就是宿主，当场请；手机上是那台 Mac 收到卡的变化后请。
    private func expectRenames(_ sessionID: String, _ names: [String]) async throws {
        try await eventually("宿主把会话 \(sessionID) 改名成 \(names)") {
            try await store.deliveryRequests(toSession: sessionID).compactMap(\.config?.name) == names
        }
    }

    private func task(of sessionID: String) async throws -> Card {
        try #require(try await store.sessionOwners([sessionID])[sessionID]?.task)
    }

    @Test func 会话一干活就有它的空任务_完成就是做完那件_会话随任务休眠_再说话才回进行中() async throws {
        let first = try await session("s1", title: "修登录")
        let second = try await session("s2", title: "补测试")
        let workspace = Workspace(services: services)
        let made = try await tasks()
        #expect(made.count == 2 && made.allSatisfy { $0.heading.isEmpty && $0.status == .inProgress && $0.parentID == nil })
        #expect(Set(made.compactMap(\.piSessionID)) == ["s1", "s2"])
        let before = try await TaskBoard.read(from: store)
        #expect(Set(before.advancing.map(\.id)) == Set(made.map { .task($0.id) }))
        for card in made {
            let name = card.piSessionID == "s1" ? "修登录" : "补测试"
            #expect(try await names(card.id, card.piSessionID!) == [name, name], "标题为空的写会话名")
        }

        try await workspace.finish(SessionListItem(state: first))
        try await workspace.finish(SessionListItem(state: second))
        #expect(workspace.sessionAsk == nil, "歇着的会话不问")
        #expect(try await tasks().allSatisfy { $0.status == .done })
        #expect(try await TaskBoard.read(from: store).advancing.isEmpty)
        try await expectSleeping(["s1", "s2"])

        let s1 = try await task(of: "s1").id
        try await macAnswersEnds()
        try await moves("s1", after: s1)
        #expect(try await TaskBoard.read(from: store).advancing.isEmpty, "Cue 叫醒问一句不算重开")
        _ = try await store.requestDelivery("还有一处白屏", to: SendTarget(kind: .piSession, name: "修登录", ref: "s1"), on: Self.mac)
        #expect(try await TaskBoard.read(from: store).advancing.map(\.id) == [.task(s1)], "他再说话，重开它最近做的那件")
        #expect(try await tasks().count == 2, "不另建任务")
    }

    @Test func 完成后归档或项目进回收站_休眠在路上的不回进行中_没歇成也不回() async throws {
        let workspace = Workspace(services: services)
        let project = try await store.createProject(name: "回收", color: "#000000")
        let archived = try await session("s1", title: "修登录")
        try await rig.runtimeRecorder(on: Self.mac).update(sessionID: "s2", state: .thinking, title: "补测试", projectID: project.id)
        try await rig.runtimeRecorder(on: Self.mac).update(sessionID: "s2", state: .settled, title: "补测试", projectID: project.id)
        let trashed = try #require(try await store.sessionItems(sessionIDs: ["s2"])["s2"]?.state)
        try await workspace.finish(SessionListItem(state: archived))
        try await workspace.finish(SessionListItem(state: trashed))
        #expect(try await TaskBoard.read(from: store).advancing.isEmpty, "完成时随卡收起")

        let first = try await task(of: "s1")
        try await workspace.archive(first.id)
        #expect(try await task(of: "s2").projectID == project.id, "建在会话所在的项目里")
        try await store.trashProject(project.id)
        #expect(try await TaskBoard.read(from: store).advancing.isEmpty, "已经叫它歇了：卡离开看板也不回进行中，不等那台 Mac 做完")

        try await macAnswersEnds(slept: false)
        #expect(try await TaskBoard.read(from: store).advancing.isEmpty, "没歇成：它的事已收尾，不再以会话回进行中")
    }

    @Test func 等你里的会话点完成_先问一句_答应了才完成它的任务() async throws {
        try await rig.runtimeRecorder(on: Self.mac).update(sessionID: "q1", state: .waitingForUser, title: "要不要推送")
        let board = try await TaskBoard.read(from: store)
        let held = try #require(board.held.first { $0.session.sessionID == "q1" })
        #expect(held.item.task.piSessionID == "q1" && held.item.task.heading.isEmpty && board.advancing.isEmpty)

        let workspace = Workspace(services: services)
        try await workspace.finish(SessionListItem(state: held.session))
        guard case .complete(_, _, let confirm) = workspace.sessionAsk else { Issue.record("在问你的会话完成前要先问"); return }
        #expect(try await task(of: "q1").status == .inProgress, "问过之前不动")

        try await confirm(workspace)
        #expect(try await task(of: "q1").status == .done)
        try await expectSleeping(["q1"])
        #expect(try await TaskBoard.read(from: store).held.isEmpty, "点了完成就不再等你，不等那台 Mac 真歇下")
    }

    @Test func 改名_改的是它的任务_看板与会话行同名_并让Agent跟着改() async throws {
        let live = try await session("s1", title: "修登录")
        let workspace = Workspace(services: services)
        try await workspace.rename(live, to: "登录页白屏")
        let own = try await task(of: "s1")
        #expect(try await tasks().count == 1 && own.heading == "登录页白屏")
        #expect(try await names(own.id, "s1") == ["登录页白屏", "登录页白屏"])
        try await expectRenames("s1", ["登录页白屏"])

        try await store.updateCard(own.id) { $0.body = "登录页白屏（Safari）\n先查缓存" }
        try await expectRenames("s1", ["登录页白屏", "登录页白屏（Safari）"])
        #expect(try await names(own.id, "s1") == ["登录页白屏（Safari）", "登录页白屏（Safari）"])

        let other = try await session("s2", title: "随便问问")
        try await workspace.rename(other, to: "问问部署")
        #expect(try await task(of: "s2").heading == "问问部署")
        #expect(try await tasks().count == 2)
        try await expectRenames("s2", ["问问部署"])

        try await rig.runtimeRecorder(on: Self.mac).update(sessionID: "h1", state: .ended, title: "很早以前的")
        let history = try #require(try await store.sessionItems(sessionIDs: ["h1"])["h1"]?.state)
        #expect(try await store.sessionOwners(["h1"])["h1"] == nil, "休眠着、没在 CuePad 里说过话的历史会话没有任务")
        try await workspace.rename(history, to: "早先的排查")
        #expect(try await store.deliveryRequests(toSession: "h1").compactMap(\.config?.name) == ["早先的排查"])
        #expect(try await store.sessionOwners(["h1"])["h1"] == nil, "改名是改设置、不算在用：不为它补任务")
    }

    @Test func 做完的任务的会话又醒了_再改名_改的是那件任务() async throws {
        let live = try await session("s1", title: "修登录")
        let workspace = Workspace(services: services)
        try await workspace.rename(live, to: "登录页白屏")
        let old = try await task(of: "s1")
        try await workspace.complete(old.id)
        try await macAnswersEnds()
        try await moves("s1", after: old.id)
        let back = try #require(try await store.sessionItems(sessionIDs: ["s1"])["s1"]?.state)

        try await workspace.rename(back, to: "注册页白屏")
        #expect(try await tasks().map(\.id) == [old.id], "不另建任务")
        #expect(try await store.card(old.id)?.heading == "注册页白屏")
        #expect(try await names(old.id, "s1") == ["注册页白屏", "注册页白屏"])
    }

    @Test func 任务标题为空_随会话改名变_改过后以任务为准() async throws {
        _ = try await session("s1", title: "修登录")
        let own = try await task(of: "s1")
        #expect(try await names(own.id, "s1") == ["修登录", "修登录"])

        let recorder = try await rig.runtimeRecorder(on: Self.mac)
        try await recorder.update(sessionID: "s1", state: .settled, title: "修登录与注册")
        #expect(try await names(own.id, "s1") == ["修登录与注册", "修登录与注册"])

        try await store.updateCard(own.id) { $0.body = "注册页" }
        try await recorder.update(sessionID: "s1", state: .settled, title: "别的名字")
        #expect(try await names(own.id, "s1") == ["注册页", "注册页"])
    }
}
