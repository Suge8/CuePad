#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SendTargetTests {
    let rig = TestApp()
    let workspace: Workspace
    let project: Project
    private var store: CueStore { rig.services.store }
    private let opened = Opened()
    private final class Opened { var extensions: [FakeExtension] = [] }

    init() async throws {
        project = try await rig.services.store.createProject(name: "Work", color: "blue")
        try await rig.services.store.setDirectory("/work", for: project.id)
        try await rig.offersPi()
        workspace = Workspace(services: rig.services)
        let changes = rig.bridge.changes()
        try rig.bridge.start()
        let services: AppServices = rig.services
        Task {
            do { try await services.consumeSessionChanges(changes) } catch { Issue.record(error) }
        }
        rig.services.startSessionFeed()
    }

    private func open(_ sessionID: String, in directory: String, pid: Int32 = 100) async throws -> FakeExtension {
        let file = FileManager.default.temporaryDirectory.appending(path: "send-target-\(UUID().uuidString).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        let ext = FakeExtension(directory: rig.socketDirectory, sessionID: sessionID, pid: pid, options: .init(cwd: directory, sessionFile: file.path))
        try ext.start()
        opened.extensions.append(ext)
        try await eventually("rig.bridge.session(id: ext.id) != nil") { rig.bridge.session(id: ext.id) != nil }
        return ext
    }

    private func end(_ ext: FakeExtension) async throws {
        ext.close(bye: "quit")
        try await eventually("rig.bridge.session(id: ext.id) == nil") { rig.bridge.session(id: ext.id) == nil }
    }

    private func leaf(in project: Project, session: String? = nil) async throws -> Card {
        guard let session else { return try await store.createTask(Self.text, in: project.id) }
        let task = try await store.createTask("修乱序", in: project.id)
        let first = try await store.createTask("复现", under: task.id)
        try await store.linkCard(first.id, toSession: session)
        return try await store.createTask(Self.text, under: task.id)
    }

    /// 同一件事里接着第一步的两步：一条会话同一时刻只做一件顶层任务，要接着用它的几步得在同一件里。
    private func nextSteps(in project: Project, session: String) async throws -> (Card, Card) {
        let task = try await store.createTask("修乱序", in: project.id)
        let first = try await store.createTask("复现", under: task.id)
        try await store.linkCard(first.id, toSession: session)
        return (try await store.createTask(Self.text, under: task.id), try await store.createTask(Self.text, under: task.id))
    }

    private static let text = "修乱序\n按首次加入时间排"

    private func remoteSession(_ id: String, title: String, state: WorkState = .settled) async throws {
        try await rig.runtimeRecorder(on: "mac-b").update(
            sessionID: id, state: state, title: title, directory: title, projectID: project.id)
    }

    @Test func 没有会话可接着用_在项目文件夹开以任务命名的新会话并绑上_没绑文件夹的建好工作区() async throws {
        let folder = rig.directory.appending(path: "work/new", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await store.setDirectory(folder.path, for: project.id)
        let root = rig.workspaces.root
        let home = try #require(try await store.project(Project.defaultID))
        let site = try await store.createProject(name: "客户/官网", color: "blue")
        let existing = root.appending(path: "客户-官网", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("留着".utf8).write(to: existing.appending(path: "notes.md"))
        try await rig.services.executor.start()

        for (project, folder) in [(project, folder), (home, root.appending(path: "Default")), (site, existing)] {
            let task = try await leaf(in: project)
            let calls = rig.host.calls.count
            workspace.handOff(task)
            try await eventually("在\(project.name)的文件夹开会话") { rig.host.calls.count > calls }
            guard case .open(let directory, let token, _, _, _) = rig.host.calls.last else {
                Issue.record("没有开新会话")
                return
            }
            let expected = folder.standardizedFileURL.pathComponents
            #expect(URL(filePath: directory).standardizedFileURL.pathComponents == expected)
            #expect(try await store.directory(of: project.id).map { URL(filePath: $0).standardizedFileURL.pathComponents } == expected)
            let request = try #require(try await store.deliveryRequests().first)
            #expect(request.mode == .known(.start) && request.target.name == "修乱序")

            #expect(try await store.outcome(of: request).status == .known(.succeeded))
            let opened = "new-\(token)"
            _ = try await eventually(store, { try $0.card(task.id)?.piSessionID }) { $0 == opened }
            #expect(rig.host.extensions[opened]?.messages.map(\.text) == [Self.text])
            let bound = try #require(try await store.card(task.id))
            #expect(bound.status == .inProgress && bound.body == Self.text)
        }
        #expect(try String(contentsOf: existing.appending(path: "notes.md"), encoding: .utf8) == "留着")
        #expect(workspace.notice == nil)
    }

    /// 规则 C：任务改名、绑定都不动会话；宿主把下一句交给会话之前，先把它的标题对齐到任务名。
    /// 接上进程时那一次对齐（`.appeared` 之后另起，读到任务名的时刻不定）先等它做完，改名与绑定都落在它之后：
    /// 不然它晚到、读到刚绑上的任务名，照规则发出的这次改名会被当成绑定发的。
    @Test func 任务改名时不动会话_下一句交给它之前先对齐标题() async throws {
        let task = try await store.createTask("修乱序", in: project.id)
        let first = try await store.createTask("复现", under: task.id)
        try await store.linkCard(first.id, toSession: "a")
        let alpha = try await open("a", in: "/work/alpha")
        let renames = { alpha.commands.compactMap { $0.json["t"] as? String == "config" ? $0.json["name"] as? String : nil } }
        try await eventually("接上时对齐到任务名") { renames() == ["修乱序"] }
        let attached = alpha.commands.count

        try await store.updateCard(task.id) { $0.body = "登录页白屏\n先查缓存" }
        let next = try await store.createTask("查缓存", under: task.id)
        try await store.linkCard(next.id, toSession: "a")
        #expect(renames() == ["修乱序"], "改名与绑定不发改名")

        try await rig.services.executor.start()
        _ = try await store.requestDelivery("接着做", to: SendTarget(kind: .piSession, name: "a", ref: "a"), on: TestApp.hostID)
        try await eventually("话送到") { alpha.messages.map(\.text) == ["接着做"] }
        let kinds = alpha.commands.dropFirst(attached).compactMap { $0.json["t"] as? String }.filter { $0 == "config" || $0 == "send" }
        #expect(renames() == ["修乱序", "登录页白屏"] && kinds == ["config", "send"], "先改名，再交这句：\(kinds)")
    }

    /// 规则 C：接上一条会话的进程时，把它的标题对齐到任务名。
    @Test func 接上会话的进程时对齐标题() async throws {
        let task = try await store.createTask("修乱序", in: project.id)
        try await rig.runtimeRecorder(on: TestApp.hostID).update(sessionID: "b", state: .ended, title: "b")
        try await store.linkCard(task.id, toSession: "b")
        let beta = try await open("b", in: "/work/beta")
        try await eventually("接上时改名") {
            beta.commands.contains { $0.json["t"] as? String == "config" && $0.json["name"] as? String == "修乱序" }
        }
    }

    /// 规则 C：一轮停下时，记下停下（与发通知）之前先把标题对齐到任务名：这一轮中途任务改了名（别的设备改的卡这时才到），停下记下时已改过名。
    /// 审查 review-sync 第五轮指出只在开始时对齐，这一轮结束时的通知仍是旧名。
    @Test func 一轮停下时先对齐标题_再记下停下() async throws {
        let task = try await store.createTask("修乱序", in: project.id)
        let alpha = try await open("a", in: "/work/alpha")
        alpha.onCommand = { [weak alpha] _, command in
            if command["t"] as? String == "config", let name = command["name"] as? String { alpha?.sendInfo(["name": name]) }
            return ["ok": true]
        }
        try await store.linkCard(task.id, toSession: "a")
        let renames = { alpha.commands.compactMap { $0.json["t"] as? String == "config" ? $0.json["name"] as? String : nil } }
        alpha.setState(["kind": "thinking"])
        try await eventually("在跑") { try await store.sessionState("a")?.state == .known(.thinking) }
        try await store.updateCard(task.id) { $0.body = "登录页白屏\n先查缓存" }
        #expect(!renames().contains("登录页白屏"), "改任务名不动会话")
        alpha.setState(["kind": "idle"])
        try await eventually("停下") { try await store.sessionState("a")?.state == .known(.settled) }
        #expect(renames().last == "登录页白屏", "记下停下时已经请过改名：\(renames())")
        try await eventually("标题跟上") { try await store.sessionState("a")?.title == "登录页白屏" }
    }

    /// 审查 review-sync 第七轮 S4、review-life L4：停下时的改名原来挡在所有会话的变化前面，Agent 不回改名时所有会话的状态与通知一起等
    /// （Pi 10 秒，别家 60 秒）；等的时候这条会话又开了一轮，这次停下就不记。现在只压后这一条会话、至多两秒，这次停下照样记下。
    @Test func 一轮停下时改名没回音_别的会话照常记下_这次停下至多等两秒也记下() async throws {
        let task = try await store.createTask("修乱序", in: project.id)
        let alpha = try await open("a", in: "/work/alpha")
        let beta = try await open("b", in: "/work/beta")
        alpha.onCommand = { _, command in command["t"] as? String == "config" ? nil : ["ok": true] }
        try await store.linkCard(task.id, toSession: "a")
        // 记进库的次序就是这样交出来的；库里前后脚的两次写入，读的人只看得到后一次
        var states: [WorkState] = []
        let handed = rig.bridge.aligningTitlesAtStop(rig.bridge.changes(), store: store, timing: rig.services.timing)
        let reading = Task { for await change in handed { if case .stateChanged(let session, _) = change, session.sessionID == "a" { states.append(session.state) } } }
        defer { reading.cancel() }
        alpha.setState(["kind": "thinking"])
        beta.setState(["kind": "thinking"])
        try await eventually("都在跑") {
            let (a, b) = (try await store.sessionState("a")?.state, try await store.sessionState("b")?.state)
            return a == .known(.thinking) && b == .known(.thinking)
        }

        let stopped = ContinuousClock.now
        alpha.setState(["kind": "waiting_user", "title": "要运行 npm test，允许吗？"])
        try await eventually("请了改名") { alpha.commands.contains { $0.json["t"] as? String == "config" } }
        beta.setState(["kind": "idle"])
        try await eventually("别的会话照常记下") { try await store.sessionState("b")?.state == .known(.settled) }
        #expect(try await store.sessionState("a")?.state == .known(.thinking), "a 的停下压着等改名")
        alpha.setState(["kind": "thinking"])
        try await eventually("a 的那次停下照样记下，接着是新的一轮") { states.suffix(2) == [.waitingForUser, .thinking] }
        #expect(ContinuousClock.now - stopped < .seconds(5), "至多等两秒，不等到 Agent 超时")
        try await eventually("新的一轮") { try await store.sessionState("a")?.state == .known(.thinking) }
    }

    @Test func 上一步绑着会话_开始时接着发进那个会话_送达后这一步绑上_不开新会话() async throws {
        let alpha = try await open("a", in: "/work/alpha")
        try await rig.services.executor.start()
        let task = try await leaf(in: project, session: "a")

        workspace.handOff(task)

        _ = try await eventually(store, { try $0.card(task.id)?.piSessionID }) { $0 == "a" }
        #expect(alpha.messages.map(\.text) == [Self.text])
        #expect(try await store.card(task.id)?.body == Self.text)
        #expect(rig.host.calls.isEmpty)
    }

    @Test func 上一步的会话结束了_开始时在后台唤醒它() async throws {
        let alpha = try await open("a", in: "/work/alpha")
        let task = try await leaf(in: project, session: "a")
        let folder = rig.directory.appending(path: "work/alpha", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = "/sessions/--work-alpha--/a.jsonl"
        try await store.upsertSession(IndexedSession(id: "a", path: file, cwd: folder.path, title: "alpha", lastActivityAt: .now), host: TestApp.hostID)
        try await rig.services.executor.start()
        try await end(alpha)

        workspace.handOff(task)

        try await eventually("唤醒后话送到") { rig.host.extensions["a"]?.messages.isEmpty == false }
        let request = try #require(try await store.deliveryRequests().first)
        #expect(request.target == SendTarget(kind: .piSession, name: "", ref: "a") && request.mode == .known(.send))
        #expect(rig.host.calls == [.resume(sessionFile: file, directory: folder.path)])
        #expect(rig.host.extensions["a"]?.messages == [SessionMessage(text: Self.text, deliveryID: request.id.uuidString)])
        #expect(workspace.notice != nil && workspace.notice?.isError == false)
        _ = try await eventually(store, { try $0.card(task.id)?.piSessionID }) { $0 == "a" }
    }

    @Test func 接着没托管过的历史会话_结束后仍算这台托管过() async throws {
        let folder = rig.directory.appending(path: "work/history", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await store.upsertSession(
            IndexedSession(id: "h", path: "/sessions/--work-history--/h.jsonl", cwd: folder.path, title: "history", lastActivityAt: .now), host: TestApp.hostID)
        #expect(try await store.hostedSessionIDs(of: .pi, host: TestApp.hostID).isEmpty)
        try await rig.services.executor.start()

        workspace.send("接着做", to: AgentTarget(session: "h"))
        try await eventually("接着它、话送到") { rig.host.extensions["h"]?.messages.isEmpty == false }
        let live = try #require(try await eventually(store, { try $0.sessionState("h") }) { $0?.hosted == true && $0?.state != .known(.ended) })
        #expect(live.launchToken == nil)

        await workspace.end(live)
        _ = try await eventually(store, { try $0.sessionState("h")?.state }) { $0 == .known(.ended) }
        #expect(workspace.notice?.isError != true)
        #expect(try await store.hostedSessionIDs(of: .pi, host: TestApp.hostID) == ["h"], "结束后不算托管过了")
    }

    @Test func 唤醒不了_会话文件不在这台Mac上_没送到_这一步不绑会话() async throws {
        let alpha = try await open("a", in: "/work/alpha")
        try await rig.services.executor.start()
        let task = try await leaf(in: project, session: "a")
        try await end(alpha)

        workspace.handOff(task)

        let request = try #require(try await eventually(store, { try $0.deliveryRequests().first }) { $0?.isOpen == false })
        #expect(request.status == .known(.failed) && request.cardID == task.id)
        #expect(rig.host.calls.isEmpty)
        #expect(try await store.card(task.id)?.piSessionID == nil)
    }

    @Test func 上一步的会话重新打开了_直接发进新开的那个() async throws {
        let first = try await open("a", in: "/work/alpha", pid: 100)
        try await rig.services.executor.start()
        let task = try await leaf(in: project, session: "a")
        try await end(first)
        let again = try await open("a", in: "/work/alpha", pid: 200)

        workspace.handOff(task)

        _ = try await eventually(store, { try $0.card(task.id)?.piSessionID }) { $0 == "a" }
        #expect(again.messages.map(\.text) == [Self.text] && first.messages.isEmpty)
        #expect(rig.host.calls.isEmpty, "没有当成已结束的去唤醒")
    }

    @Test func Mac开始与Cue开工_交到同一个地方_别的Mac上的会话正忙也不先问() async throws {
        try await remoteSession("r", title: "atlas", state: .thinking)
        let (forMac, forCue) = try await nextSteps(in: project, session: "r")
        try await eventually("sessionFeed.live == [r]") { rig.services.sessionFeed.live.map(\.state.sessionID) == ["r"] }
        workspace.handOff(forMac)
        let mac = try #require(try await eventually(store, { try $0.deliveryRequests().first }) { $0 != nil })
        #expect(mac.hostID == "mac-b" && mac.mode == .known(.send) && mac.target == SendTarget(kind: .piSession, name: "atlas", ref: "r"))
        #expect(rig.host.calls.isEmpty && rig.bridge.sessions.isEmpty, "本机没有执行它")
        #expect(try await store.card(forMac.id)?.piSessionID == nil, "还没送达，这一步还没绑上")
        await #expect(throws: CueStoreError.stepInHand("复现")) { try await store.startLeaf(forCue.id, host: TestApp.hostID, cue: true) }
        #expect(try await store.deliveryRequests().map(\.id) == [mac.id], "Cue 被退回时什么都没写")
        try await remoteSession("r", title: "atlas")
        #expect(try await store.withdrawDelivery(mac.id))
        let cue = try await store.startLeaf(forCue.id, host: TestApp.hostID, cue: true)
        #expect(cue.target.ref == "r" && cue.hostID == mac.hostID)

        try await remoteSession("gone", title: "relic", state: .ended)
        let (endedForMac, endedForCue) = try await nextSteps(in: project, session: "gone")
        workspace.handOff(endedForMac)
        let macWake = try await eventually(store, { try $0.deliveryRequests().first { $0.target.ref == "gone" } }) { $0 != nil }!
        #expect(try await store.withdrawDelivery(macWake.id))
        let cueWake = try await store.startLeaf(endedForCue.id, host: TestApp.hostID, cue: true)
        #expect(macWake.hostID == "mac-b" && cueWake.hostID == "mac-b" && cueWake.target.ref == "gone")

        let fresh = try await leaf(in: project)
        let cueLaunch = try await store.startLeaf(fresh.id, host: TestApp.hostID, cue: true)
        #expect(try await store.withdrawDelivery(cueLaunch.id))
        workspace.handOff(fresh)
        let macLaunch = try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.start) } }) { $0 != nil }!
        #expect(macLaunch.launch?.name == "修乱序" && cueLaunch.launch?.name == "修乱序")
        #expect(macLaunch.launch?.project == cueLaunch.launch?.project && macLaunch.hostID == cueLaunch.hostID)
        #expect(macLaunch.target.name == cueLaunch.target.name)
    }
}
#endif
