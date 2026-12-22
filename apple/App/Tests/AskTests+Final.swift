#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 审查 feat/ask @ 8d37e8f92 合主干那一半：借用与主干的去向规则（规则 A 的休眠、宿主补任务、"他说过话"）放在一起走。
extension AskTests {
    /// 同伴问出的那一轮在跑时他点了完成（这件事离开了它）：答完随任务休眠，会话结束。发问方之后再读回答，仍是答完、读得到那句，
    /// 不是"会话结束了"。
    @Test func 审5_同伴那一轮里他点了完成_答完随任务休眠_发问方之后再读仍是答完() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        _ = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        let task = try #require(try await services.store.sessionOwners(["target"])["target"]?.leaf.id)
        try await userTalks("问问 target", to: "asker")
        let asking = try agentRuns("ask", "target", "日志放哪了？", "--wait", "60", "--json", in: "asker")
        try await eventually("target 收到这句") { target.messages.count == 2 }
        target.setState(["kind": "thinking"])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.askedBy == "asker" && $0?.state.isWorking == true }
        try await services.store.setStatus(task, .done)
        try answers("在 /var/log", in: "target")
        let waited = try await asking.json()
        #expect(waited["status"] as? String == "answered", "--wait：\(waited)")
        let id = try #require(waited["id"] as? String)
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.ended) }
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "休眠之后再读：\(read)")
    }

    /// 同上，钉住先后：答完与随任务休眠都已落库，`--wait` 第一次读才来。第一次读到的就是答完，不是"会话结束了"。
    @Test func 答完随任务休眠之后才开始等_第一次读到的就是答完() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        _ = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        let task = try #require(try await services.store.sessionOwners(["target"])["target"]?.leaf.id)
        try await userTalks("问问 target", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()["id"] as? String)
        try await eventually("target 收到这句") { target.messages.count == 2 }
        target.setState(["kind": "thinking"])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.askedBy == "asker" && $0?.state.isWorking == true }
        try await services.store.setStatus(task, .done)
        try answers("在 /var/log", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.ended) && $0?.lastReply == "在 /var/log" }
        let read = try await agentRuns("ask", "--reply", id, "--wait", "60", "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "休眠之后才等：\(read)")
    }

    /// 同伴那一轮跑到一半他结束了会话：中止也给这一轮收了尾（各家记 answeredAt），发问方读到的是被打断，不把那半截当答完。
    @Test func 同伴那一轮跑到一半他结束了会话_发问方读到被打断_不把半截当答完() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        _ = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        try await userTalks("问问 target", to: "asker")
        let id = try #require(try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()["id"] as? String)
        try await eventually("target 收到这句") { target.messages.count == 2 }
        target.setState(["kind": "thinking"])
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.askedBy == "asker" && $0?.state.isWorking == true }
        try #require(rig.host.sessionFiles["target"]).reply("我先看看")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.lastReply == "我先看看" }
        _ = try await services.store.requestEnd(of: SendTarget(kind: .piSession, name: "target", ref: "target"), on: TestApp.hostID)
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.ended) }
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "interrupted", "\(read)")
    }

    /// 他把事从会话上解绑（它自成一件事，闲着就休眠）：同伴这时问它，不因这一句给它多建一件事。
    @Test func 审5_解绑之后同伴问它_看板上不因这一句多一件事() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        _ = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        let task = try #require(try await services.store.sessionOwners(["target"])["target"]?.leaf.id)
        try await services.store.unbindSession(from: task)
        try await userTalks("问问 target", to: "asker")
        let asked = try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").result()
        try await Task.sleep(for: .milliseconds(300))
        let owner = try await services.store.sessionOwners(["target"])["target"]
        #expect(asked.code == 1 && asked.err.contains("asleep"), "解绑后闲着的会话该随任务休眠、不收问话：\(asked)")
        #expect(owner == nil, "同伴问一句，它挂上了一件：\(String(describing: owner?.task.body))；问的结果 \(asked)；它收到 \(target.messages.count) 句")
    }

    /// 同伴那一段出错停下，他在失败卡上点重跑：重跑的一轮还给他那句，答完照常推；发问方读回答仍是出错，不连着重跑那一轮。
    @Test func 审5_同伴那一轮出错_他点重跑的一轮算他的_照常推_发问方读到出错() async throws {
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
        target.setState(["kind": "error", "error": "模型挂了"])
        let waited = try await asking.json()
        #expect(waited["status"] as? String == "failed", "--wait：\(waited)")
        let failed = try #require(try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.error) && $0?.askedBy == "asker" })
        _ = await Workspace(services: services).retry(failed).value
        try await eventually("重跑交到 target") { target.commands.contains { $0.json["t"] as? String == "retry" } }
        try answers("在 /var/log", in: "target")
        let done = try #require(try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.settled) && $0?.lastReply == "在 /var/log" && $0?.answered == true
        })
        #expect(done.askedBy == nil && done.turnOpener?.delivery == mine.id && done.notify != nil, "重跑的一轮：\(String(describing: done.turnOpener)) \(String(describing: done.notify))")
        let id = try #require(waited["id"] as? String)
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "failed" && read["reply"] as? String == "", "重跑之后再读：\(read)")
    }
    /// 同伴那一轮停下来要批准（主干这次给回答带上了问题标识）：他答了这一问，这一轮仍是同伴的（答话不是落进对话的一句），
    /// 接着答完不推；发问方读到回答。
    @Test func 审5_同伴那一轮停下来要批准_他答了这一问_仍是同伴的_发问方读到回答() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        _ = try await userTalks("看看日志", to: "target")
        try answers("日志没问题", in: "target")
        _ = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.state == .known(.settled) && $0?.answered == true }
        try await userReads("target")
        try await userTalks("问问 target", to: "asker")
        let asked = try await agentRuns("ask", "target", "日志放哪了？", "--json", in: "asker").json()
        let id = try #require(asked["id"] as? String)
        try await eventually("target 收到这句") { target.messages.count == 2 }
        target.setState(["kind": "thinking"])
        target.sendInfo(["question": ["id": "p1", "kind": "confirm", "text": "允许读 /var/log？"]])
        target.setState(["kind": "waiting_user", "title": "允许读 /var/log？"])
        let stopped = try #require(try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.waitingForUser) && $0?.question?.promptID == "p1"
        })
        #expect(stopped.askedBy == "asker")
        let question = try #require(stopped.question)
        let answer = try await services.answer(.confirmed(true), to: question, in: stopped)
        _ = try await eventually(services.store, { try $0.deliveryRequest(answer.id) }) { $0?.status == .known(.succeeded) }
        target.sendInfo(["question": NSNull()])
        try answers("在 /var/log", in: "target")
        let done = try #require(try await eventually(services.store, { try $0.sessionState("target") }) {
            $0?.state == .known(.settled) && $0?.lastReply == "在 /var/log" && $0?.answered == true
        })
        #expect(done.askedBy == "asker" && done.notify == nil, "他答了批准，这一轮就成了他的：\(String(describing: done.turnOpener)) \(String(describing: done.notify))")
        let read = try await agentRuns("ask", "--reply", id, "--json", in: "asker").json()
        #expect(read["status"] as? String == "answered" && read["reply"] as? String == "在 /var/log", "\(read)")
    }
}
#endif
