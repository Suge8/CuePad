#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 别的会话问的那句借用会话一段（`CueStore.turnOwner`）：到会话真的歇下之后、不经 CuePad 又开一轮为止，然后还给问之前那位。
extension AskTests {
    /// Cue 对会话说一句、它开始干活：这一轮是 Cue 开的。
    @discardableResult
    func cueTalks(_ text: String, to session: String) async throws -> DeliveryRequest {
        let request = try await services.store.speak(text, to: session, host: TestApp.hostID, cue: true)
        try await eventually("\(session) 收到 Cue 那句") { try await services.store.deliveryRequest(request.id)?.status == .known(.succeeded) }
        rig.host.extensions[session]?.setState(["kind": "thinking"])
        try await eventually("\(session) 这一轮由 Cue 开") { try await services.store.sessionState(session)?.turnOpener?.delivery == request.id }
        return request
    }

    /// Agent 自己又开了一轮、还在跑（不经 CuePad）。
    func agentStartsOwnTurn(in session: String) async throws -> SessionState? {
        let before = try await services.store.sessionState(session)?.turnStartedAt ?? .distantPast
        try await Task.sleep(for: .milliseconds(5))
        rig.host.extensions[session]?.setState(["kind": "thinking"])
        return try await eventually(services.store, { try $0.sessionState(session) }) {
            $0?.state.isWorking == true && ($0?.turnStartedAt ?? .distantPast) > before
        }
    }

    /// 在跑的这一轮又走了一步（跑起一个工具），库里写下。
    func agentSteps(in session: String) async throws -> SessionState? {
        rig.host.extensions[session]?.setState(["kind": "tool", "tool": "bash", "detail": "make clean"])
        return try await eventually(services.store, { try $0.sessionState(session) }) { $0?.state == .known(.tool) }
    }

    /// Cue 此刻对这条会话说一句：说不了时交回库给的理由。
    func cueInterjects(_ text: String, in session: String) async throws -> String? {
        do {
            let request = try await services.store.speak(text, to: session, host: TestApp.hostID, cue: true)
            let done = try await eventually(services.store, { try $0.deliveryRequest(request.id) }) { $0?.isOpen == false }
            return done?.status == .known(.succeeded) ? nil : "没交出：\(String(describing: done?.failure))"
        } catch CueStoreError.cannotSpeakNow(_, let why) {
            return why
        }
    }

    /// 1. 歇下那一条仍是同伴的：开轮者仍是那句问话，不推、不算他的新回复，--wait 读回回答。
    @Test func 借用1_同伴那一轮歇下仍归同伴_不推_不算新回复_wait读回() async throws {
        let sessions = try await hosted("asker", "target")
        let mine = try await askedAfterYou(sessions)
        let asked = try #require(try await asks.last)
        let state = try #require(try await services.store.sessionState("target"))
        #expect(state.state == .known(.settled) && state.turnOpener?.delivery == asked.id && state.askedBy == "asker",
                "歇下时开轮者：\(String(describing: state.turnOpener))，他那句是 \(mine.id)")
        #expect(state.notify == nil, "推了：\(String(describing: state.notify))")
        #expect(try await looks("target").status == .idle, "算成了他的新回复")
    }

    /// 3. 还回去的那一轮是他原来那句、原来的轮号：那句已经问过别人，就不能再问。
    @Test func 借用3_还给他的那一轮原来问过别人_不能再问() async throws {
        let sessions = try await hosted("asker", "target", "third")
        let mine = try await userTalks("看看日志", to: "target")
        let first = try await agentRuns("ask", "third", "你那边日志呢？", "--json", in: "target").result()
        #expect(first.code == 0, "\(first)")
        try await eventually("third 收到") { sessions["third"]?.messages.count == 1 }
        try answers("我这边也没问题", in: "third")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        _ = try await eventually(services.store, { try $0.sessionState("third") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        try await askedOnce(sessions)

        let state = try await agentOwnTurn(in: "target", says: "后台的清理做完了")
        #expect(state?.turnOpener?.delivery == mine.id && state?.askedBy == nil, "开轮者：\(String(describing: state?.turnOpener))")
        let again = try await agentRuns("ask", "third", "再问一句", in: "target").result()
        #expect(again.code == 1 && again.err.contains("already asked once"), "\(again)")
        #expect(sessions["third"]?.messages.count == 1)
    }

    /// 3. 借之前是 Cue 开的：借用期间 Cue 插不进去；还回去之后 Agent 自己开的一轮又是 Cue 的，Cue 能插话（桥手里仍是那句问话）。
    @Test func 借用3_借之前是Cue开的_还回去之后Cue又能插话() async throws {
        let sessions = try await hosted("asker", "target")
        let cue = try await cueTalks("把日志整理一下", to: "target")
        try answers("整理好了", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }

        try await userTalks("问问 target", to: "asker")
        let asking = try agentRuns("ask", "target", "日志放哪了？", "--wait", "60", "--json", in: "asker")
        try await eventually("target 收到这句") { sessions["target"]?.messages.count == 2 }
        sessions["target"]?.setState(["kind": "thinking"])
        try await eventually("target 在答同伴") { try await services.store.sessionState("target")?.askedBy == "asker" }
        let borrowed = try await cueInterjects("先停一下", in: "target")
        #expect(borrowed?.contains("别的会话问它的话") == true, "借用期间 Cue 插话：\(String(describing: borrowed))")
        try answers("在 /var/log", in: "target")
        #expect(try await asking.json()["status"] as? String == "answered")

        let own = try await agentStartsOwnTurn(in: "target")
        #expect(own?.turnOpener == TurnOpener(delivery: cue.id, cue: true), "开轮者：\(String(describing: own?.turnOpener))")
        let step = try await agentSteps(in: "target")
        #expect(step?.turnOpener == TurnOpener(delivery: cue.id, cue: true), "桥仍报着那句问话，又算回了同伴：\(String(describing: step?.turnOpener))")
        #expect(try await cueInterjects("先停一下", in: "target") == nil)
        try await eventually("target 收到 Cue 插的话") { sessions["target"]?.messages.last?.text.contains("先停一下") == true }
    }

    /// 4. 借用期间他说了一句：这一轮从此是他的，歇下照常推，之后 Agent 自己开的一轮不还给借之前的 Cue，Cue 不能插话打断他。
    @Test func 借用4_借用期间他说了一句_这一轮是他的_不还给借之前的Cue() async throws {
        let sessions = try await hosted("asker", "target")
        try await cueTalks("把日志整理一下", to: "target")
        try answers("整理好了", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }

        try await userTalks("问问 target", to: "asker")
        _ = try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()
        try await eventually("target 收到这句") { sessions["target"]?.messages.count == 2 }
        sessions["target"]?.setState(["kind": "thinking"])
        try await eventually("target 在答同伴") { try await services.store.sessionState("target")?.askedBy == "asker" }
        await Workspace(services: services).send("顺便把测试补上", to: AgentTarget(session: "target")).value
        let said = try #require(try await eventually(services.store, { store in
            try store.deliveryRequests(toSession: "target").last { $0.content == "顺便把测试补上" }
        }) { $0?.status == .known(.succeeded) })
        try await eventually("这一轮从他那句起是他的") { try await services.store.sessionState("target")?.turnOpener?.delivery == said.id }
        try answers("在 /var/log，测试也补好了", in: "target")
        let settled = try #require(try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.settled) && $0?.lastReply == "在 /var/log，测试也补好了" && $0?.answered == true
        })
        #expect(settled.askedBy == nil && settled.notify != nil, "他的这一轮歇下：\(String(describing: settled.askedBy)) \(String(describing: settled.notify))")

        let own = try await agentStartsOwnTurn(in: "target")
        #expect(own?.turnOpener?.delivery == said.id, "开轮者：\(String(describing: own?.turnOpener))")
        let refused = try await cueInterjects("先停一下", in: "target")
        #expect(refused?.contains("他发起的一轮") == true, "Cue 插进了他的这一轮：\(String(describing: refused))")
    }

    /// 借之前认不出谁开的（从没跟他说过话的会话）：还回去之后，那句问话的来源照样读得出，发问方仍读得到回答，对话里仍标着是它问的。
    @Test func 借用_借之前认不出谁开的_还回去之后仍认得这次询问() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("问问 target", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()["id"] as? String)
        try await eventually("target 收到这句") { sessions["target"]?.messages.count == 1 }
        try answers("在 /var/log", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.settled) && $0?.askedBy == "asker" && $0?.answered == true
        }
        let state = try await agentOwnTurn(in: "target", says: "后台的清理做完了")
        #expect(state?.turnOpener == nil && state?.askedBy == nil, "还给认不出谁开的：\(String(describing: state?.turnOpener))")
        let later = try await agentRuns("ask", "--reply", String(id.prefix(8)), "--json", in: "asker").json()
        #expect(later["status"] as? String == "answered", "\(later)")
        let digest = try await SessionDigest.read(SessionState.recordID(sessionID: "target"), sessionID: "target", from: services.store)
        let asked = Chat.entries(digest.messages, previews: [], deliveries: [], outgoing: [], origins: digest.origins, askers: digest.askers, at: .always()).filter { $0.role == .user }
        #expect(asked.first?.asked?.session == "asker", "对话里不再标着是 asker 问的")
    }

    /// 同伴那一轮出错停着、又报了一次出错（原因变了，没开新的一轮）：仍在同伴那一段里，到下一轮开始才还。
    @Test func 借用_同伴那一轮出错停着_再报一次出错不算开了新一轮() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        try await userTalks("问问 target", to: "asker")
        _ = try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()
        try await eventually("target 收到这句") { target.messages.count == 1 }
        target.setState(["kind": "thinking"])
        target.setState(["kind": "error", "error": "构建挂了：磁盘满"])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.error) && $0?.askedBy == "asker" }
        target.setState(["kind": "error", "error": "构建又挂了：权限不够"])
        let again = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.detail?.contains("权限不够") == true }
        #expect(again?.askedBy == "asker", "再报一次出错就还掉了：\(String(describing: again?.turnOpener))")
    }

    /// 5. 借之前是谁的记在库里：问完之后 App 重开过，Agent 自己开的一轮照样还给他那句；桥仍报着同伴那句，
    /// 这一轮之后每一步的写入都不再算回同伴。
    @Test func 借用5_同伴那一轮歇下后App重开_Agent自己开的一轮仍还给他() async throws {
        let sessions = try await hosted("asker", "target")
        let mine = try await askedAfterYou(sessions)
        await rig.services.executor.beginStop()()
        rig.relaunch().start()
        let own = try await agentStartsOwnTurn(in: "target")
        #expect(own?.turnOpener?.delivery == mine.id && own?.askedBy == nil, "开轮者：\(String(describing: own?.turnOpener))")
        #expect(rig.bridge.sessions.first { $0.sessionID == "target" }?.turnOpener?.delivery != mine.id, "桥手里仍是同伴那句")
        let step = try await agentSteps(in: "target")
        #expect(step?.turnOpener?.delivery == mine.id, "又算回了同伴：\(String(describing: step?.turnOpener))")
        try #require(rig.host.sessionFiles["target"]).reply("后台的清理做完了")
        sessions["target"]?.setState(["kind": "idle"])
        let done = try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.settled) && $0?.lastReply == "后台的清理做完了" && $0?.answered == true
        }
        #expect(done?.turnOpener?.delivery == mine.id && done?.notify != nil, "这一轮歇下：\(String(describing: done?.turnOpener)) \(String(describing: done?.notify))")
    }
}
#endif
