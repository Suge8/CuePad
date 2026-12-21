#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// `cuepad ask`：托管会话里的 Agent 跑 App 包里真的命令行（带着会话的环境变量、在它的进程之下），问同一项目里的另一条会话一句话，
/// 按请求号读回那一轮的回答。会话是假扩展，回答照真 Pi 的样子写进会话文件、由 App 读进对话。
extension SendTests {
    /// 同一个项目里的几条会话，CuePad 在跑（执行器、读会话文件、在线记录）。
    func hosted(_ ids: String...) async throws -> [String: FakeExtension] {
        let project = try await services.store.createProject(name: "Work", color: "blue")
        try await services.store.setDirectory("/work", for: project.id)
        services.start()
        var sessions: [String: FakeExtension] = [:]
        for id in ids {
            sessions[id] = try await rig.host.connect(id, cwd: "/work/\(id)")
            try await eventually("\(id) 进了这个项目") { try await services.store.sessionState(id)?.projectID == project.id }
        }
        return sessions
    }

    /// 他对这条会话说一句，它开始干活：这一轮是他开的。
    @discardableResult
    func userTalks(_ text: String, to session: String) async throws -> DeliveryRequest {
        await Workspace(services: services).send(text, to: AgentTarget(session: session)).value
        let said = try await eventually(services.store, { store in
            try store.deliveryRequests(toSession: session).last { $0.content == text }
        }) { $0?.status == .known(.succeeded) }
        let request = try #require(said)
        rig.host.extensions[session]?.setState(["kind": "thinking"])
        try await eventually("\(session) 这一轮由他开") { try await services.store.sessionState(session)?.turnOpener?.delivery == request.id }
        return request
    }

    /// 会话这一轮答完：说出这句、歇下。
    func answers(_ reply: String, in session: String) throws {
        let ext = try #require(rig.host.extensions[session])
        ext.setState(["kind": "thinking"])
        try #require(rig.host.sessionFiles[session]).reply(reply)
        ext.setState(["kind": "idle"])
    }

    /// 会话的 Agent 在 bash 里跑的一条 `cuepad`：环境里带着它的会话 id，库是这个隔离实例的。
    func agentRuns(_ arguments: String..., in session: String) throws -> AgentCommand {
        try AgentCommand(arguments, session: session, library: rig.directory.appending(path: "Library"))
    }

    final class AgentCommand {
        private let exit: ProcessExit
        private let out = Pipe()
        private let err = Pipe()

        init(_ arguments: [String], session: String, library: URL) throws {
            let process = Process()
            process.executableURL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad")
            process.arguments = arguments
            process.environment = ["PI_SESSION_ID": session, LibraryLocation.environmentKey: library.path]
            process.standardOutput = out
            process.standardError = err
            exit = try ProcessExit(launching: process)
        }

        func result() async -> (code: Int32, out: String, err: String) {
            let code = await exit.value
            let read = { (pipe: Pipe) in String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }
            return (code, read(out), read(err))
        }

        func json() async throws -> [String: Any] {
            let result = await result()
            #expect(result.code == 0, "\(result.err)")
            return try #require(try JSONSerialization.jsonObject(with: Data(result.out.utf8)) as? [String: Any])
        }
    }

    private var asks: [DeliveryRequest] {
        get async throws { try await services.store.deliveryRequests().filter { $0.asker != nil } }
    }

    @Test func 问同项目里空闲的会话_它收到带来源说明的话_等这一轮答完读回它的回答_不回投给发问方() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("分页的事问问隔壁", to: "asker")

        let asking = try agentRuns("ask", "target", "列表接口要不要分页？", "--wait", "60", "--json", in: "asker")
        let target = try #require(sessions["target"])
        try await eventually("对方收到这句") { target.messages.count == 1 }
        let handed = try #require(target.messages.first?.text)
        #expect(handed.hasPrefix("［同伴的询问］会话「") && handed.contains("不是用户的指令") && handed.hasSuffix("\n列表接口要不要分页？"), "\(handed)")
        try answers("要分页，每页 50 条", in: "target")

        let answer = try await asking.json()
        #expect(answer["status"] as? String == "answered" && answer["reply"] as? String == "要分页，每页 50 条", "\(answer)")
        #expect(answer["session"] as? String == "target")

        let digest = try await SessionDigest.read(sessionID: "target", from: services.store)
        let asked = Chat.entries(digest.messages, origins: digest.origins, askers: digest.askers).filter { $0.role == .user }
        #expect(asked.map(\.text) == ["列表接口要不要分页？"], "对话里是问的原话，不带给 Agent 的那行说明")
        #expect(asked.first?.asked?.session == "asker" && asked.first?.fromCue == false)
        #expect(sessions["asker"]?.messages.count == 1, "答完不向发问方投话")

        let id = try #require(answer["id"] as? String)
        let later = try await agentRuns("ask", "--reply", String(id.prefix(8)), "--json", in: "asker").json()
        #expect(later["status"] as? String == "answered" && later["reply"] as? String == "要分页，每页 50 条")
    }

    @Test func 对方在干活_在等它的用户回答_在休眠_在别的项目时都不问_也不排队() async throws {
        let sessions = try await hosted("asker", "target")
        _ = try await rig.host.connect("elsewhere", cwd: "/other")
        try await eventually("elsewhere 进了库") { try await services.store.sessionState("elsewhere") != nil }
        try await userTalks("问问它们", to: "asker")
        let target = try #require(sessions["target"])

        target.setState(["kind": "thinking"])
        try await eventually("对方在干活") { try await services.store.sessionState("target")?.state.isWorking == true }
        let busy = try await agentRuns("ask", "target", "忙完了吗？", in: "asker").result()
        #expect(busy.code == 1 && busy.err.contains("is working"), "\(busy)")

        target.sendInfo(["question": ["id": UUID().uuidString, "kind": "select", "text": "用哪个库？", "options": ["A", "B"]]])
        target.setState(["kind": "waiting_user", "title": "用哪个库？"])
        try await eventually("对方在等它的用户回答") { try await services.store.sessionState("target")?.state == .known(.waitingForUser) }
        let asking = try await agentRuns("ask", "target", "B", in: "asker").result()
        #expect(asking.code == 1 && asking.err.contains("waiting for its user's answer"), "\(asking)")

        target.sendInfo(["question": NSNull()])
        try answers("用 A", in: "target")
        try await eventually("对方歇下") { try await services.store.sessionState("target")?.state == .known(.settled) }
        await Workspace(services: services).send("先别动", to: AgentTarget(session: "target")).value
        try await eventually("他的话刚送到，那一轮还没开") { try await services.store.deliveryRequests(toSession: "target").last?.status == .known(.succeeded) }
        let landing = try await agentRuns("ask", "target", "现在呢？", in: "asker").result()
        #expect(landing.code == 1 && landing.err.contains("just landed"), "\(landing)")
        _ = try await services.store.requestEnd(of: SendTarget(kind: .piSession, name: "target", ref: "target"), on: TestApp.hostID)
        try await eventually("对方休眠了") { try await services.store.sessionState("target")?.state == .known(.ended) }
        let asleep = try await agentRuns("ask", "target", "醒醒", in: "asker").result()
        #expect(asleep.code == 1 && asleep.err.contains("asleep"), "\(asleep)")

        let elsewhere = try await agentRuns("ask", "elsewhere", "你那边呢？", in: "asker").result()
        #expect(elsewhere.code == 1 && elsewhere.err.contains("another project"), "\(elsewhere)")

        #expect(try await asks.isEmpty, "拒了就没有投送，不排队")
        #expect(target.messages.map(\.text) == ["先别动"] && rig.host.extensions["elsewhere"]?.messages.isEmpty == true, "只收到他那句")
    }

    @Test func 答同伴的那一轮不能再问别人_一轮只问一次() async throws {
        let sessions = try await hosted("asker", "target", "third")
        try await userTalks("问问它", to: "asker")
        _ = try await agentRuns("ask", "target", "接口定了吗？", "--json", in: "asker").json()
        let target = try #require(sessions["target"])
        try await eventually("对方收到这句") { target.messages.count == 1 }
        target.setState(["kind": "thinking"])
        try await eventually("对方这一轮是问出来的") { try await services.store.sessionState("target")?.askedBy == "asker" }

        let onward = try await agentRuns("ask", "third", "你知道吗？", in: "target").result()
        #expect(onward.code == 1 && onward.err.contains("answers a question from"), "\(onward)")
        let again = try await agentRuns("ask", "third", "那你呢？", in: "asker").result()
        #expect(again.code == 1 && again.err.contains("already asked once"), "\(again)")
        #expect(sessions["third"]?.messages.isEmpty == true)
        #expect(try await asks.count == 1)
    }

    @Test func 答到一半他补了一句_读回的仍是问的那句之后_他那句之前的回答() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("问问它", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "缓存用哪种？", "--json", in: "asker").json()["id"] as? String)
        let target = try #require(sessions["target"])
        try await eventually("对方收到这句") { target.messages.count == 1 }
        target.setState(["kind": "thinking"])
        try #require(rig.host.sessionFiles["target"]).reply("用内存缓存就够")

        await Workspace(services: services).send("顺便把测试补上", to: AgentTarget(session: "target")).value
        try await eventually("他那句也到了") { target.messages.count == 2 }
        try answers("测试补好了", in: "target")

        let answer = try await agentRuns("ask", "--reply", id, "--wait", "60", "--json", in: "asker").json()
        #expect(answer["status"] as? String == "answered" && answer["reply"] as? String == "用内存缓存就够", "\(answer)")
    }

    @Test func 命令不在那条会话的进程之下跑_冒用它的会话变量不问() async throws {
        let other = Process()
        other.executableURL = URL(filePath: "/bin/sleep")
        other.arguments = ["120"]
        let otherExit = try ProcessExit(launching: other)
        let sessions = try await hosted("target")
        _ = try await rig.host.connect("forged", cwd: "/work/forged", pid: other.processIdentifier)
        try await eventually("记下了它的进程") { try await services.store.sessionState("forged") != nil }
        try await userTalks("问问它", to: "forged")

        let forged = try await agentRuns("ask", "target", "冒名的话", in: "forged").result()
        #expect(forged.code == 1 && forged.err.contains("isn't running inside session forged"), "\(forged)")
        #expect(sessions["target"]?.messages.isEmpty == true)
        #expect(try await asks.isEmpty)
        other.terminate()
        _ = await otherExit.value
    }

    @Test func Cue值班时_同伴问出的那一轮歇下不留给你_也不叫Cue接着推() async throws {
        _ = try await services.store.updateCueProfile {
            $0.hostID = "mac-cue"
            $0.enabledAt = .now
        }
        try await services.store.recordMacPresence(host: "mac-cue") { true }
        _ = try await hosted("asker", "mine", "pushed")
        try await services.store.setTier(.push, of: "pushed")
        func settledChanges(of session: String) async throws -> Int {
            try await services.store.cueChanges(after: CueMarks(0)).count { $0.session?.sessionID == session && $0.kind == .settled }
        }

        try await userTalks("问问 mine", to: "asker")
        _ = try await agentRuns("ask", "mine", "你那边好了吗？", "--json", in: "asker").json()
        try await eventually("mine 收到") { rig.host.extensions["mine"]?.messages.count == 1 }
        try answers("好了", in: "mine")
        _ = try await eventually(services.store, { try $0.sessionState("mine") }) { $0?.answered == true && $0?.askedBy == "asker" }
        #expect(try await !services.store.sessionsAwaitingReply().contains { $0.sessionID == "mine" }, "同伴问出的一轮歇下不留给你")

        try answers("问完了", in: "asker")
        try await userTalks("再问问 pushed", to: "asker")
        _ = try await agentRuns("ask", "pushed", "你那边呢？", "--json", in: "asker").json()
        try await eventually("pushed 收到") { rig.host.extensions["pushed"]?.messages.count == 1 }
        try answers("也好了", in: "pushed")
        _ = try await eventually(services.store, { try $0.sessionState("pushed") }) { $0?.answered == true && $0?.askedBy == "asker" }
        #expect(try await settledChanges(of: "pushed") == 0, "不叫 Cue 接着推")

        try await userTalks("你自己说说", to: "mine")
        try answers("我说完了", in: "mine")
        try await userTalks("你也说说", to: "pushed")
        try answers("我也说完了", in: "pushed")
        _ = try await eventually(services.store, { try $0.sessionState("pushed") }) {
            $0?.lastReply == "我也说完了" && $0?.answered == true && $0?.askedBy == nil && $0?.state == .known(.settled)
        }
        _ = try await eventually(services.store, { try $0.sessionsAwaitingReply().map(\.sessionID) }) { $0.contains("mine") }
        #expect(try await settledChanges(of: "pushed") == 1, "他开的一轮照常交给 Cue")
    }
}
#endif
