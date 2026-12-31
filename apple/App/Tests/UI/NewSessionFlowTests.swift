@testable import CueStore
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct NewSessionFlowTests {
    /// `page`：开着那件任务的一页发出去；`task`：没开着，从别处开始它
    nonisolated enum Entry: Sendable, CaseIterable, CustomTestStringConvertible {
        case form, task, page
        var testDescription: String { "\(self)" }
    }

    let app = TestApp()
    var store: CueStore { app.services.store }
    #if os(macOS)
    let host = TestApp.hostID
    #else
    let host = "mac-a"

    init() async throws {
        try await store.recordMacAgents(host: host, name: "Mac", [MacAgent(kind: .pi, model: nil, models: [])])
    }
    #endif

    private func open(_ entry: Entry, in workspace: Workspace) async throws -> (Card, SessionLaunching, () -> Task<Void, Never>?) {
        let task = try await store.createTask("修乱序\n先复现")
        let choice = AgentModelChoice(agents: [], agent: .pi, model: nil, thinking: nil)
        switch entry {
        case .form:
            workspace.openNewSession()
            let start = try #require(workspace.newSession), place = try await place
            return (task, workspace.sessionLaunching(.form), {
                workspace.submitSession(in: place, draft: ComposerDraft(text: "修乱序"), choice: choice, opened: Workspace.entering(start))
            })
        case .task, .page:
            #if os(macOS)
            try await app.offersPi()
            #endif
            if entry == .page { workspace.enter(task: task.id) }
            return (task, workspace.sessionLaunching(.card(task.id)), { workspace.handOff(task.id) })
        }
    }

    private var place: ProjectFolders.LaunchPlace? {
        get async throws {
            let project = try #require(try await store.project(Project.defaultID))
            #if os(macOS)
            return ProjectFolders.launchPlaces(projects: [project], bindings: [], host: host, workMac: nil).first
            #else
            return ProjectFolders.launchPlaces(projects: [project], bindings: [], host: nil, workMac: host).first
            #endif
        }
    }

    private func mac(answers outcome: DeliveryOutcome, _ launching: SessionLaunching, until phase: (LaunchProgress.Phase) -> Bool) async throws {
        let executor = DeliveryExecutor(store: store, hostID: host, onIssue: { Issue.record("\($0)") }) { _, _ in outcome }
        try await executor.start()
        try await eventually("入口读到 Mac 写回的结果") { phase(launching.phase(at: app.services.speech)) }
        await executor.stop()
    }

    private func unconfirmedThenClosed(in workspace: Workspace) async throws -> (SessionLaunching, SessionLaunch, () -> Void, () -> Task<Void, Never>?) {
        let (_, launching, submit) = try await open(.form, in: workspace)
        await submit()?.value
        let first = try #require(launching.launch)
        try await mac(answers: .unconfirmed(.verbatim("不知道开没开")), launching) { if case .unconfirmed = $0 { true } else { false } }
        let start = workspace.newSession
        workspace.newSession = nil
        return (launching, first, { workspace.newSession = start }, submit)
    }

    private var requests: Set<UUID> { get async throws { Set(try await store.deliveryRequests().map(\.id)) } }

    @Test(arguments: Entry.allCases)
    func 首次开_没开成直接重试替换旧请求_认领后各回各处(entry: Entry) async throws {
        let workspace = Workspace(services: app.services)
        let (task, launching, submit) = try await open(entry, in: workspace)
        await submit()?.value
        let first = try #require(launching.launch)
        #expect(try await requests == [first.request])
        #expect(try await store.deliveryRequest(first.request)?.launch?.prompt?.hasPrefix("修乱序") == true)

        try await mac(answers: .failed(.verbatim("文件夹不在了")), launching) { $0 == .failed(.reported("文件夹不在了")) }
        #expect(launching.outcome(at: app.services.speech)?.text == "文件夹不在了")
        await submit()?.value
        #expect(!launching.confirmingAgain, "明确没开成不问")
        let second = try #require(launching.launch)
        #expect(try await requests == [second.request], "重试替换失败的那条")

        let token = try #require(try await store.deliveryRequest(second.request)?.launch?.token)
        try await StateRecorder(store: store, hostID: host).update(sessionID: "s1", state: .thinking, title: "修乱序", launchToken: token)
        try await eventually("认领到新会话") { launching.launch == nil }
        let route: SessionRoute? = if case .session(let route) = workspace.mainRoute { route } else { nil }
        switch entry {
        case .form:
            #expect(workspace.newSession == nil)
            #expect(route?.sessionID == "s1", "输入框收起，进入新会话")
        case .task: #expect(route == nil, "没开着它那一页，不换页")
        case .page: #expect(route?.sessionID == "s1" && route?.page == task.id, "还是那一页，就地成为那条对话")
        }
    }

    /// 分了几步的：整件事那一页就地成为手上那一步的对话；它的会话歇了，下一步那一页写的是它、交给的也是它，话还在路上时再点还是进它。
    @Test func 分步的那件_页跟着手上那一步走_下一步接着歇了的会话() async throws {
        #if os(macOS)
        try await app.offersPi()
        #endif
        let workspace = Workspace(services: app.services), recorder = StateRecorder(store: store, hostID: host)
        func shown() -> SessionRoute? { if case .session(let route) = workspace.mainRoute { route } else { nil } }
        let task = try await store.createTask("发版"), first = try await store.createTask("改版本号", under: task.id), next = try await store.createTask("打包", under: task.id)

        workspace.enter(task: task.id)
        await workspace.handOff(first.id)?.value
        let token = try #require(try await store.deliveryRequests().first?.launch?.token)
        try await recorder.update(sessionID: "s1", state: .thinking, title: "发版", launchToken: token)
        try await eventually("第一步开出会话") { shown()?.sessionID == "s1" }
        #expect(shown()?.page == task.id, "还是整件事那一页")

        try await store.completeTask(first.id)
        try await recorder.update(sessionID: "s1", state: .ended)
        workspace.enter(task: next.id)
        let here = workspace.localHost
        #expect(try store.snapshot { try TaskFacts.read(next.id, here: here, from: $0)?.options.planned?.state.sessionID }.value == "s1", "页上写的是它")
        await workspace.handOff(next.id)?.value
        #expect(shown()?.sessionID == "s1" && shown()?.page == next.id, "交给的也是它")
        workspace.back()
        workspace.enter(task: next.id)
        #expect(shown()?.sessionID == "s1" && shown()?.unbegun == nil, "Mac 还没收到，再点不是没发出去的样子")

        let elsewhere = try await store.createTask("在终端里开了工的")
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        workspace.enter(task: elsewhere.id)
        try await recorder.update(sessionID: "s2", state: .thinking, title: "终端")
        try await store.bindSession("s2", to: elsewhere.id)
        try await eventually("开着的那一页也换过去") { shown()?.sessionID == "s2" && shown()?.page == elsewhere.id }
    }

    @Test(arguments: ["", "先看日志"])
    func 没开成后改了正文再开_说的是现在的(body: String) async throws {
        let workspace = Workspace(services: app.services)
        let (task, launching, submit) = try await open(.task, in: workspace)
        await submit()?.value
        try await mac(answers: .failed(.verbatim("没登录")), launching) { $0 == .failed(.reported("没登录")) }
        try await store.updateCard(task.id) { $0.body = body }
        await submit()?.value
        let again = try #require(launching.launch)
        #expect(try await store.deliveryRequest(again.request)?.launch?.prompt == body.nonEmpty)
    }

    @Test(arguments: [Entry.form, .task])
    func 未确认先问_取消不动原请求与草稿_确认后另开(entry: Entry) async throws {
        let workspace = Workspace(services: app.services)
        let (_, launching, submit) = try await open(entry, in: workspace)
        await submit()?.value
        let first = try #require(launching.launch)
        try await mac(answers: .unconfirmed(.verbatim("不知道开没开")), launching) { if case .unconfirmed = $0 { true } else { false } }

        #expect(submit() == nil)
        #expect(launching.confirmingAgain, "可能已开过，先问")
        launching.confirmingAgain = false
        #expect(try await requests == [first.request])
        #expect(launching.launch == first)
        if entry == .form { #expect(workspace.newSession != nil, "输入框还在") }

        await launching.launchAgain()?.value
        let second = try #require(launching.launch)
        #expect(second != first)
        #expect(try await requests == [first.request, second.request])
        #expect(try await store.deliveryRequest(first.request)?.status == .known(.unconfirmed), "原请求保留")
    }

    @Test func 新会话的输入框空着不开会话() async throws {
        let workspace = Workspace(services: app.services)
        workspace.openNewSession()
        let start = try #require(workspace.newSession)
        let choice = AgentModelChoice(agents: [], agent: .pi, model: nil, thinking: nil)
        #expect(workspace.submitSession(in: try await place, draft: ComposerDraft(text: " \n"), choice: choice, opened: Workspace.entering(start)) == nil)
        #expect(try await requests.isEmpty)
        #expect(workspace.newSession != nil, "输入框留着")
    }

    @Test func 任务已有没收尾的请求_接上它不另开() async throws {
        let workspace = Workspace(services: app.services)
        let (task, launching, submit) = try await open(.task, in: workspace)
        let other = try await store.requestLaunch(LaunchRequest(project: Project.defaultID, prompt: nil, token: "elsewhere"), title: "修乱序", on: host, card: task.id)
        #expect(submit() == nil)
        #expect(launching.launch?.request == other.id, "先查这件任务有没有没收尾的请求（重启过、在别的设备上发的）：接上它，不另开")
        #expect(try await requests == [other.id])
    }

    @Test func 未确认后关上_晚到的认领照样收尾() async throws {
        let workspace = Workspace(services: app.services)
        let (launching, first, _, _) = try await unconfirmedThenClosed(in: workspace)
        #expect(launching.launch == first, "可能已开过：关上也接着等")

        let token = try #require(try await store.deliveryRequest(first.request)?.launch?.token)
        try await StateRecorder(store: store, hostID: host).update(sessionID: "s1", state: .thinking, title: "修乱序", launchToken: token)
        try await eventually("晚到的认领收尾这一次") { launching.launch == nil }
        let route: SessionRoute? = if case .session(let route) = workspace.mainRoute { route } else { nil }
        #if os(macOS)
        #expect(route?.sessionID == "s1", "Mac 的输入框关了也进入新会话")
        #else
        #expect(route == nil, "手机的输入框关了就留在原处")
        #endif
    }

    @Test func 未确认后关上再开_再开照样先问() async throws {
        let workspace = Workspace(services: app.services)
        let (launching, first, reopen, submit) = try await unconfirmedThenClosed(in: workspace)
        reopen()
        #expect(launching.outcome(at: app.services.speech)?.text == "不知道开没开", "重开写着上一次的原因")
        #expect(submit() == nil)
        #expect(launching.confirmingAgain, "关一次不能绕过确认")
        await launching.launchAgain()?.value
        #expect(try await requests == [first.request, try #require(launching.launch).request])
    }

    #if os(macOS)
    @Test func 开始用这个项目上次选的那家_没选过的项目用最近一次选的() async throws {
        let workspace = Workspace(services: app.services), settings = app.services.settings
        try await store.recordMacAgents(host: host, name: "测试 Mac", [.pi, .codex].map { MacAgent(kind: $0, model: nil, models: []) })
        let table = try await store.createProject(name: "圆桌", color: "#000000")
        let flow = try await store.createProject(name: "Flow", color: "#000000")
        func started(in project: UUID) async throws -> AgentKind? {
            let task = try await store.createTask("修乱序", in: project)
            await workspace.handOff(task.id)?.value
            return try await store.deliveryRequests().first { $0.cardID == task.id }?.launch?.agent
        }

        settings.setLaunchPreference(for: table.id) { $0.agent = .codex }
        #expect(try await started(in: table.id) == .codex)
        #expect(try await started(in: flow.id) == .codex, "没选过的项目用最近一次选的")
        settings.setLaunchPreference(for: flow.id) { $0.agent = .pi }
        #expect(try await started(in: flow.id) == .pi)
        #expect(try await started(in: table.id) == .codex, "各项目记各自的")
    }
    #endif
}
