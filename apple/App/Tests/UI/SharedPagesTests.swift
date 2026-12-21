import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SharedPagesTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    // MARK: 回收站

    @Test func 回收站列出删除的项目与卡片_永久删除项目连同它的卡() async throws {
        let project = try await store.createProject(name: "旧项目", color: "#000000")
        _ = try await store.createCard(in: project.id, body: "项目里的一条")
        _ = try await store.createCard(in: project.id, body: "项目里的另一条")
        let lone = try await store.createCard(body: "单独删的\n补一句")
        try await store.trashProject(project.id)
        try await store.trashCard(lone.id)

        let summary = try await TrashSummary.read(from: store)
        #expect(summary.projects.map(\.title) == ["旧项目"] && summary.projects.map(\.detail) == ["2 条"])
        #expect(summary.cards.map(\.title) == ["单独删的"])

        Workspace(services: app.services).purge(try #require(summary.projects.first))
        let after = try await eventually(store, { try TrashSummary.read(from: $0) }) { $0.projects.isEmpty }
        #expect(after.cards.map(\.id) == [lone.id])
        #expect(try await store.project(project.id) == nil)
        #expect(try await store.cards(in: project.id).isEmpty)
    }

    /// 会话自己的那件任务没写字：看板上用会话的标题当名字，删了回收站里列着它、同一个名字。
    @Test func 删掉会话自己那件没写字的任务_回收站里用会话的标题当名字() async throws {
        let recorder = try await app.runtimeRecorder(on: TestApp.hostID)
        try await recorder.update(sessionID: "s1", state: .thinking, title: "修登录页")
        try await recorder.update(sessionID: "s1", state: .settled)
        let own = try #require(try await eventually(store, { try $0.sessionOwners(["s1"])["s1"]?.task }) { $0 != nil })
        try await store.trashCard(own.id)
        #expect(try await TrashSummary.read(from: store).cards.map(\.title) == ["修登录页"])
    }

    @Test func 回收站恢复后提示落点_点它过去() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let card = try await store.createCard(in: project.id, body: "项目里的一条")
        let loose = try await store.createCard(body: "没有项目的一条")
        try await store.trashCard(card.id)
        try await store.trashCard(loose.id)
        let workspace = Workspace(services: app.services)
        let summary = try await TrashSummary.read(from: store)

        func restored(_ item: TrashItem) async throws -> Workspace.Notice? {
            workspace.restore(item)
            try await eventually("workspace.notice != nil") { workspace.notice != nil }
            defer { workspace.notice = nil }
            return workspace.notice
        }
        let inProject = try await restored(try #require(summary.cards.first { $0.id == card.id }))
        #expect(inProject?.link == .project(project.id))
        let home = try await restored(try #require(summary.cards.first { $0.id == loose.id }))
        #expect(home?.link == .project(Project.defaultID))

        try await store.trashProject(project.id)
        let whole = try await restored(try #require(try await TrashSummary.read(from: store).projects.first))
        #expect(whole?.link == .project(project.id))
    }

    #if os(iOS)
    @Test func 历史会话跨午夜时钟快二十秒_同一时间段只出现一次() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3_600))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23, minute: 59, second: 50)))
        let recorder = StateRecorder(store: store, hostID: "mac-a")
        for (id, date) in [("future", now + 20), ("today", now - 3_600), ("week", now - 3 * 86_400)] {
            try await recorder.update(sessionID: id, state: .ended, title: id, times: SessionTimes(stateSince: date, busySince: nil))
        }
        let list = try await SessionListData.read(text: "", historyLimit: SessionListData.pageSize, at: .always(at: now), from: store)
        let before = TimeSection.split(list.ended, date: \.state.stateSince, now: now, calendar: calendar)
        #expect(before.map(\.section) == [.today, .thisWeek])
        #expect(before.first?.items.map(\.state.sessionID) == ["future", "today"])
        #expect(before.flatMap(\.items).count == 3)
        #expect(Set(before.flatMap(\.items).map(\.id)).count == 3)
        let after = TimeSection.split(list.ended, date: \.state.stateSince, now: now + 21, calendar: calendar)
        #expect(after.map(\.section) == [.today, .yesterday, .thisWeek])
        #expect(after.flatMap(\.items).count == 3)
    }

    @Test func 新会话认领时_时间异常的历史仍只有一组和一份会话() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let recorder = StateRecorder(store: store, hostID: "mac-a")
        let now = Date.now
        for (id, date) in [("future", now.addingTimeInterval(90 * 86_400)), ("today", now), ("past", now.addingTimeInterval(-90 * 86_400))] {
            try await recorder.update(sessionID: id, state: .ended, title: id, times: SessionTimes(stateSince: date, busySince: nil))
        }
        func checkList() async throws {
            let list = try await SessionListData.read(text: "", historyLimit: SessionListData.pageSize, at: .always(), from: store)
            let sections = list.historyRuns.map(\.section)
            let rows = list.pinned + list.now + list.historyRuns.flatMap(\.items)
            #expect(Set(sections).count == sections.count)
            #expect(Set(rows.map(\.id)).count == rows.count)
            #expect(Set(rows.map(\.state.sessionID)).isSuperset(of: ["future", "today", "past"]))
            #expect(rows.filter { $0.state.sessionID == "new" }.count == 1)
        }
        let launch = try await app.services.launchSession(
            in: project.id, prompt: "检查重连", title: project.shownName, on: "mac-a", card: nil, agent: .pi)
        try await recorder.update(sessionID: "new", state: .thinking, title: "新会话", launchToken: launch.token)
        #expect(try await launch.progress(from: store).claimed?.sessionID == "new")
        try await checkList()
    }
    #endif

    // MARK: 新会话进度

    @Test func 新会话从发出到认领_失败带着原因() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let request = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: nil, token: "tok-1"), title: "圆桌", on: "mac-a", card: nil)
        func phase() async throws -> LaunchProgress.Phase {
            try await SessionLaunch(request: request.id, token: "tok-1").progress(from: store).phase(at: .always())
        }
        guard case .sending = try await phase() else { Issue.record("发出后应是在路上：\(try await phase())"); return }

        let executor = DeliveryExecutor(store: store, hostID: "mac-a", onIssue: { _ in }) { _, _ in .succeeded }
        try await executor.start()
        _ = try await eventually(store, { try SessionLaunch(request: request.id, token: "tok-1").progress(from: $0).phase(at: .always()) }) { $0 == .opening }
        #expect(try await phase() == .opening)

        try await StateRecorder(store: store, hostID: "mac-a").update(sessionID: "s1", state: .thinking, title: "圆桌", launchToken: "tok-1")
        let claimed = try await SessionLaunch(request: request.id, token: "tok-1").progress(from: store)
        #expect(claimed.phase(at: .always()) == .claimed && claimed.claimed?.sessionID == "s1")
        await executor.stop()

        let refused = try await store.requestLaunch(LaunchRequest(project: project.id, prompt: nil, token: "tok-2"), title: "圆桌", on: "mac-b", card: nil)
        let failing = DeliveryExecutor(store: store, hostID: "mac-b", onIssue: { _ in }) { _, _ in .failed(.verbatim("文件夹不在了")) }
        try await failing.start()
        _ = try await eventually(store, { try $0.deliveryRequest(refused.id)?.isOpen }) { $0 == false }
        await failing.stop()
        #expect(try await SessionLaunch(request: refused.id, token: "tok-2").progress(from: store).phase(at: .always()) == .failed(.reported("文件夹不在了")))
    }
}
