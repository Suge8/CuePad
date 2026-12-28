import CueStore
import Foundation
import Testing
@testable import CuePad

#if os(macOS)
@Suite(.releasesLibraries)
struct ProjectsTests {
    let rig = TestApp()
    var services: AppServices { rig.services }
    var store: CueStore { services.store }

    private func observing(_ workspace: Workspace) -> Task<Void, Never> {
        Task { await workspace.follow() }
    }

    @Test func 头一次启动主区是进展_重开摆回记下的布局_摆回的项目已删就退回项目列表_数字键按当下顺序取() async throws {
        _ = try await store.createProject(name: "A", color: "#000000")
        let pinned = try await store.createProject(name: "B", color: "#000000")
        try await store.updateProject(pinned.id) { $0.isPinned = true }
        services.settings.navigationPane = .projects
        let workspace = Workspace(services: services)
        let catalog = observing(workspace)
        defer { await catalog.stop() }
        try await eventually("目录读到三个项目") { workspace.catalog?.projects.count == 3 }
        #expect(workspace.mainRoute == .progress)

        let fresh = Workspace(services: services)
        let freshCatalog = observing(fresh)
        defer { await freshCatalog.stop() }
        #expect(fresh.mainRoute == .progress && fresh.shownPane == .progress)
        let last = try await store.createProject(name: "C", color: "#000000")
        try await store.updateProject(last.id) { $0.isPinned = true }
        try await eventually("fresh.catalog?.projects.first?.id == last.id") { fresh.catalog?.projects.first?.id == last.id }

        fresh.showProject(number: 1)
        #expect(fresh.mainRoute == .project(last.id) && fresh.shownPane == .projects && fresh.currentProject == last.id)
        fresh.showProject(number: 3)
        let third = try #require(fresh.catalog?.projects[2].id)
        #expect(fresh.mainRoute == .project(third) && third != last.id)
        fresh.showProject(number: 9)
        #expect(fresh.mainRoute == .project(third))
        fresh.saveLayout()
        #expect(Workspace(services: services).mainRoute == .project(third), "记下的布局，重开摆回")
        fresh.select(.shelf)
        #expect(fresh.mainRoute == .shelf)

        for project in try await store.projects() where !project.isDefault { try await store.trashProject(project.id) }
        await #expect(throws: CueStoreError.defaultProjectUndeletable) { try await store.trashProject(Project.defaultID) }
        let only = Workspace(services: services)
        await only.reconcileCurrentProject()
        #expect(only.mainRoute == .shelf && only.currentProject == nil, "摆回的项目已删，退回项目列表")
    }

    @Test func 进展选了项目_全部归档只归档这个项目做完的_选全部才归档别的() async throws {
        let near = try await store.createProject(name: "A", color: "#000000"), far = try await store.createProject(name: "B", color: "#000000")
        let mine = try await store.createTask("这里做完的", in: near.id), theirs = try await store.createTask("别处做完的", in: far.id)
        for id in [mine.id, theirs.id] { try await store.setStatus(id, .done) }
        let workspace = Workspace(services: services)
        let catalog = observing(workspace)
        defer { await catalog.stop() }
        workspace.showProgress(of: near.id)
        try await eventually("范围认到项目 A") { workspace.scopedProject == near.id }

        try await workspace.archiveCompletedTasks()
        #expect(try await store.card(mine.id)?.archivedAt != nil)
        #expect(try await store.card(theirs.id)?.archivedAt == nil)

        workspace.projectScope = nil
        try await workspace.archiveCompletedTasks()
        #expect(try await store.card(theirs.id)?.archivedAt != nil)
        try await #require(workspace.notice?.action).run(workspace)
        #expect(try await store.card(theirs.id)?.archivedAt == nil)
        #expect(try await store.card(mine.id)?.archivedAt != nil, "前一次归档的不跟着回来")
    }

    @Test func 往失效项目存东西_落到默认项目_写入时被删则纠正并提示() async throws {
        let trashed = try await store.createProject(name: "A", color: "#000000")
        try await store.trashProject(trashed.id)
        let workspace = Workspace(services: services)

        for target in [UUID(), trashed.id] { #expect(try await workspace.createCard(body: "想法", in: target).projectID == Project.defaultID) }
        #expect(try await store.cards(in: Project.defaultID).map(\.body) == ["想法", "想法"])
        #expect(try await workspace.createTask("跟进", in: UUID()).projectID == Project.defaultID)
        let live = try await store.createProject(name: "B", color: "#000000")
        #expect(try await workspace.createCard(body: "想法", in: live.id).projectID == live.id)

        workspace.show(.project(live.id))
        let target = workspace.currentProject
        try await store.trashProject(live.id)
        let card = try await workspace.createCard(body: "晚了一步", in: try #require(target))
        #expect(card.projectID == Project.defaultID && workspace.currentProject == nil && workspace.notice?.tone == .plain(.folder))
        workspace.notice = nil
        let doomed = try await store.createProject(name: "C", color: "#000000")
        try await store.trashProject(doomed.id)
        let task = try await workspace.createTask("跟进", in: doomed.id)
        #expect(task.projectID == Project.defaultID && workspace.notice?.tone == .plain(.folder))
    }

    @Test func 别处删掉正看着的项目_主区回到项目列表() async throws {
        let shown = try await store.createProject(name: "A", color: "#000000"), under = try await store.createProject(name: "B", color: "#000000")
        let workspace = Workspace(services: services)
        let catalog = observing(workspace)
        defer { await catalog.stop() }
        try await eventually("目录读到 A、B") { workspace.catalog?.project(under.id) != nil }
        workspace.show(.project(shown.id))
        try await store.trashProject(shown.id)
        try await eventually("主区离开 A") { workspace.mainRoute == .shelf }
    }

    @Test func 别处把正编辑的卡删进回收站_编辑留着_彻底删掉才收起_主区留在项目() async throws {
        let project = try await store.createProject(name: "A", color: "#000000")
        let card = try await store.createCard(in: project.id, body: "一条")
        let workspace = Workspace(services: services)
        let catalog = observing(workspace)
        defer { await catalog.stop() }
        try await eventually("目录读到 A") { workspace.catalog?.project(project.id) != nil }
        workspace.show(.project(project.id))
        workspace.open(card)
        #expect(workspace.openCard == card.id)
        _ = try await store.trashCard(card.id)
        try await eventually("编辑器读到它进了回收站") { try await store.card(card.id)?.deletedAt != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(workspace.openCard == card.id, "只进了回收站：编辑器留着，接着敲的字不丢")
        try await store.purgeCard(card.id)
        try await eventually("彻底删掉后编辑收起") { workspace.openCard == nil }
        #expect(workspace.mainRoute == .project(project.id))
    }

    @Test func 别处删掉开着气泡的任务_气泡收起() async throws {
        let project = try await store.createProject(name: "A", color: "#000000")
        let task = try await store.createTask("跟进", in: project.id)
        let workspace = Workspace(services: services)
        let catalog = observing(workspace)
        defer { await catalog.stop() }
        try await eventually("目录读到 A") { workspace.catalog?.project(project.id) != nil }
        workspace.show(.project(project.id))
        workspace.openTask(task)
        #expect(workspace.openTask?.task == task.id)
        _ = try await store.trashCard(task.id)
        try await eventually("气泡收起") { workspace.openTask == nil }
        #expect(workspace.mainRoute == .project(project.id))
    }
}
#endif

#if os(iOS)
@Suite(.releasesLibraries)
struct ProjectsNavigationTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    private func navigation() -> Workspace { Workspace(services: app.services) }

    @Test func 书架点进项目_新建落在这个项目_深链进项目() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let workspace = Workspace(services: app.services)

        let phone = navigation()
        phone.select(.shelf)
        phone.push(.project(project.id))
        #expect(try await workspace.createTask("补重连用例", in: try #require(phone.currentProject)).projectID == project.id)
        phone.select(.progress)
        #expect(phone.currentProject == nil)
        phone.open(DeepLink.project(project.id))
        #expect(phone.currentProject == project.id)
    }

    @Test func 手机_别处把正编辑的卡删进回收站_编辑页留着_彻底删掉才收起_删掉正看着的项目_退回书架() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let card = try await store.createCard(in: project.id, body: "一条")
        let phone = navigation()
        let catalog = Task { await phone.follow() }
        defer { catalog.cancel() }
        try await eventually("目录读到项目") { phone.catalog?.project(project.id) != nil }
        phone.select(.shelf)
        phone.push(.project(project.id))
        phone.showEditor(card.id)
        let editing = phone.path
        _ = try await store.trashCard(card.id)
        try await eventually("读到它进了回收站") { try await store.card(card.id)?.deletedAt != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(phone.path == editing, "只进了回收站：编辑页留着，接着敲的字不丢")
        try await store.purgeCard(card.id)
        try await eventually("彻底删掉后编辑页收起") { phone.path == [.project(project.id)] }
        phone.push(.session(UUID(), sessionID: "a"))
        try await store.trashProject(project.id)
        try await eventually("项目页抽掉了") { !phone.path.contains(.project(project.id)) }
        #expect(phone.narrowTab == .projects && phone.path.count == 1, "从它点开的会话还开着")
        phone.back()
        #expect(phone.mainRoute == .shelf)
    }

    @Test func iPad宽屏_别处把正编辑的卡删进回收站_编辑留着_彻底删掉才收起_删掉正看着的项目_回到项目列表() async throws {
        let project = try await store.createProject(name: "圆桌", color: "#000000")
        let card = try await store.createCard(in: project.id, body: "一条")
        let pad = navigation()
        pad.setLayout(.wide)
        let catalog = Task { await pad.follow() }
        defer { catalog.cancel() }
        try await eventually("目录读到项目") { pad.catalog?.project(project.id) != nil }
        pad.show(.project(project.id))
        pad.showEditor(card.id)
        #expect(pad.openCard == card.id && pad.mainRoute == .project(project.id))
        _ = try await store.trashCard(card.id)
        try await eventually("读到它进了回收站") { try await store.card(card.id)?.deletedAt != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(pad.openCard == card.id, "只进了回收站：编辑器留着，接着敲的字不丢")
        try await store.purgeCard(card.id)
        try await eventually("彻底删掉后编辑收起") { pad.openCard == nil }
        #expect(pad.mainRoute == .project(project.id))
        try await store.trashProject(project.id)
        try await eventually("主区离开项目") { pad.mainRoute == .shelf }
    }
}
#endif
