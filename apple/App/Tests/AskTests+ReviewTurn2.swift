#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 审查 327fcee7d（借用由库认）：借之前认不出谁开的会话还回去、还回去之后读回、投送请求清掉之后、连着被两条会话问、出错之后。
extension AskTests {
    /// 从没跟他说过话的会话（开轮者认不出，`Loan.from` 为空）被问、答完，Agent 自己又开一轮：还回去之后那句问话仍认得出，
    /// 发问方照样读回、对话里仍标着是谁问的，之后每一步都不再算回同伴那句。
    @Test func 审4_从没说过话的会话被问_还回去之后仍认得出那句问话() async throws {
        let sessions = try await hosted("asker", "target")
        try await userTalks("问问 target", to: "asker")
        let asking = try agentRuns("ask", "target", "日志放哪了？", "--wait", "60", "--json", in: "asker")
        try await eventually("target 收到这句") { sessions["target"]?.messages.count == 1 }
        try answers("在 /var/log", in: "target")
        let id = try #require(try await asking.json()["id"] as? String)
        _ = try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.askedBy == "asker" && $0?.state == .known(.settled) && $0?.answered == true
        }

        let own = try await agentStartsOwnTurn(in: "target")
        #expect(own?.turnOpener == nil && own?.askedBy == nil, "还回去：\(String(describing: own?.turnOpener))")
        let step = try await agentSteps(in: "target")
        #expect(step?.turnOpener == nil && step?.askedBy == nil, "又算回了同伴那句：\(String(describing: step?.turnOpener)) \(String(describing: step?.askedBy))")

        let again = try await agentRuns("ask", "--reply", id, "--json", in: "asker").result()
        #expect(again.code == 0 && again.out.contains("在 /var/log"), "还回去之后读回：\(again)")
        let digest = try await SessionDigest.read(SessionState.recordID(sessionID: "target"), sessionID: "target", from: services.store)
        let asked = Chat.entries(digest.messages, previews: [], deliveries: [], outgoing: [], origins: digest.origins, askers: digest.askers, at: .always()).filter { $0.role == .user }
        #expect(asked.first?.asked?.session == "asker", "对话里这句不再标着是 asker 问的：\(String(describing: asked.first))")
    }

    /// 还回去之后 Agent 自己开的一轮做完、说了话：读回的仍只是同伴那一段的回答，不带上后面这一轮的话（这一轮已不是同伴的）。
    /// 同一次询问在那一轮跑到一半（它说的已读进对话）与跑完时读到的一样。
    @Test func 审4_还回去之后Agent自己那一轮做完_读回只有同伴那一段() async throws {
        let sessions = try await hosted("asker", "target")
        _ = try await askedAfterYou(sessions)
        let id = try #require(try await asks.last?.id)
        let running = try await agentStartsOwnTurn(in: "target")
        #expect(running?.askedBy == nil)
        try #require(rig.host.sessionFiles["target"]).reply("后台的清理做完了")
        try await eventually("那一轮说的读进对话") {
            try await services.store.chatMessages(of: "target").contains { $0.text == "后台的清理做完了" }
        }
        let midway = try await agentRuns("ask", "--reply", id.uuidString, "--json", in: "asker").json()
        sessions["target"]?.setState(["kind": "idle"])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.settled) && $0?.lastReply == "后台的清理做完了" && $0?.answered == true
        }
        let read = try await agentRuns("ask", "--reply", id.uuidString, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "\(read)")
        #expect(midway["status"] as? String == read["status"] as? String && midway["reply"] as? String == read["reply"] as? String,
                "那一轮跑到一半与跑完读到的不一样：\(midway) → \(read)")
    }

    /// 问的那条投送请求清掉之后（同步传上去就清，没同步留七天）只剩发送记录：借用照样从它认、还了也记在它上面，
    /// 之后每一步都不再算回同伴，发问方照样读回。
    @Test func 审4_投送请求清掉之后_借用与已还都从发送记录认() async throws {
        let sessions = try await hosted("asker", "target")
        let mine = try await askedAfterYou(sessions)
        let id = try #require(try await asks.last?.id)
        try await services.store.deleteExpiredDeliveries(at: .now.addingTimeInterval(8 * 86_400))
        #expect(try await services.store.deliveryRequest(id) == nil, "问的那条请求没清掉")
        let own = try await agentStartsOwnTurn(in: "target")
        #expect(own?.turnOpener?.delivery == mine.id && own?.askedBy == nil, "开轮者：\(String(describing: own?.turnOpener))")
        let step = try await agentSteps(in: "target")
        #expect(step?.turnOpener?.delivery == mine.id, "又算回了同伴：\(String(describing: step?.turnOpener))")
        let read = try await agentRuns("ask", "--reply", id.uuidString, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "\(read)")
    }

    /// 连着被两条会话问（第一段没还就来了第二问）：第二问记下的借之前仍是他那句，都歇下之后 Agent 自己开的一轮回到他那句；
    /// 第一问读回的只是它那一段。
    @Test func 审4_连着被两条会话问_之后Agent自己开的一轮回到他那句() async throws {
        let sessions = try await hosted("asker", "asker2", "target")
        let mine = try await askedAfterYou(sessions)
        let first = try #require(try await asks.last?.id)
        try await askedOnce(sessions, by: "asker2", answer: "还是 /var/log")
        let own = try await agentOwnTurn(in: "target", says: "后台的清理做完了")
        #expect(own?.turnOpener?.delivery == mine.id && own?.askedBy == nil && own?.notify != nil, "开轮者：\(String(describing: own?.turnOpener))")
        let read = try await agentRuns("ask", "--reply", first.uuidString, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "\(read)")
    }

    /// 同伴那一轮出错停下，之后 Agent 自己开的一轮（不是重跑：后台的活做完、定时醒来）做完：出错也结束同伴那一段，
    /// 这一轮还给他那句，照常推。
    @Test func 审4_同伴那一轮出错之后_Agent自己开的一轮不是重跑_照常推() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        let mine = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        try await userTalks("问问 target", to: "asker")
        let asking = try agentRuns("ask", "target", "日志放哪了？", "--wait", "60", "--json", in: "asker")
        try await eventually("target 收到这句") { target.messages.count == 2 }
        target.setState(["kind": "thinking"])
        target.setState(["kind": "error", "error": "rate limited"])
        _ = try await asking.result()
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.error) }
        let own = try await agentOwnTurn(in: "target", says: "后台的清理做完了")
        #expect(own?.turnOpener?.delivery == mine.id && own?.askedBy == nil && own?.notify != nil,
                "出错之后 Agent 自己开的一轮：\(String(describing: own?.turnOpener)) \(String(describing: own?.askedBy))")
        let id = try #require(try await asks.last?.id)
        let read = try await agentRuns("ask", "--reply", id.uuidString, "--json", in: "asker").json()
        #expect(read["status"] as? String == "failed" && read["reply"] as? String == "", "还回去之后读回仍是那一段出错停下：\(read)")
    }
}
#endif
