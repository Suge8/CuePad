#if os(macOS)
import CueAgent
import CueBridge
@testable import CueStore
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad

extension CueHostTests {
    @Test func 自己醒来出错后隔一会儿重试() async throws {
        let rig = try await Rig(failingOnce: ["醒来：刚启用"], prepare: Rig.handOverWork)
        try await rig.message(.cue, containing: "我看了一眼", skippingBackoff: true)
        #expect(rig.model.errors == 1)
        try await rig.settleTask(titled: "修好登录页 先出一次错")
        try await rig.message(.cue, containing: "登录页那边歇下了", skippingBackoff: true)
        #expect(rig.model.errors == 2)
        #expect(try await rig.store.cueMessages().allSatisfy { !$0.text.contains("bad things happened") })
        await rig.stop()
    }

    @Test func 自己醒来重试也出错才告诉你_这次停下留给你() async throws {
        let rig = try await Rig()
        try await rig.settleTask(titled: "修好登录页 先出两次错")
        try await rig.message(.cue, containing: "bad things happened", skippingBackoff: true)
        #expect(rig.model.errors == 2)
        #expect(try await rig.store.cueMessages().filter { $0.text.contains("bad things happened") }.count == 1)
        try await eventually("Cue 没处理成的停下留给你") { try await rig.store.sessionsAwaitingReply().count == 1 }
        await rig.stop()
    }

    @Test func 自己醒来做完_告诉你结果() async throws {
        let rig = try await Rig()
        try await rig.settleTask(titled: "修好登录页 请收一下")
        let report = try await rig.message(.cue, containing: "已完成")
        #expect(report.text.contains("- 登录测试全过"))
        try await eventually("收下任务有了结果") { rig.model.answered("结果已告诉用户") }
        try await rig.roundDone()
        #expect(try await rig.store.card(try #require(report.taskID))?.status == .done)
        await rig.stop()
    }

    @Test func Cue忙着时你点完成的一步_做完这一轮叫醒它_它自己做完的不叫() async throws {
        let rig = try await Rig()
        let gate = rig.model.server.gate()
        rig.model.server.on({ $0.prompt.contains("把甲收了") }) {
            $0.step == 0 ? .call("task", ["action": "done", "task": "甲"]) : .held(gate, then: .say("收好了"))
        }
        let top = try await rig.store.createTask("整件事")
        _ = try await rig.store.createTask("甲", under: top.id)
        let his = try await rig.store.createTask("乙", under: top.id), rest = try await rig.store.createTask("丙", under: top.id)
        try await rig.remoteMac().update(sessionID: "remote-1", state: .thinking, title: "丙", turnStartedAt: .now)
        try await rig.store.linkCard(rest.id, toSession: "remote-1")
        try await rig.say("把甲收了")
        try await eventually("Cue 做完甲、这一轮还没完") { gate.waiting > 0 }
        try await Workspace(services: rig.services).complete(his.id)
        gate.openForever()
        try await rig.message(.cue, containing: "收好了")
        try await rig.message(.cue, containing: "登录页那边歇下了")
        try await rig.roundDone()
        try await rig.reconciled()
        let woke = rig.rounds.filter(\.wake.isSessionActivity).flatMap(\.sent)
        let done = woke.joined(separator: "\n").split(separator: "\n").filter { $0.contains("[完成]") }
        #expect(woke.count == 1 && done.count == 1 && done.first?.contains("乙") == true, "\(woke)")
        #expect(try await rig.store.children(of: top.id).filter { $0.status == .done }.map(\.heading).sorted() == ["乙", "甲"])
        await rig.stop()
    }

    @Test func 重来那一轮里你点完成的一步_这一轮又出错_随后照样告诉它一次() async throws {
        let rig = try await Rig()
        let gate = rig.model.server.gate()
        rig.model.server.on({ $0.prompt.contains("上一轮出错重试") }) { _ in .held(gate, then: .fail("bad things happened")) }
        let top = try await rig.store.createTask("整件事 先出一次错")
        let first = try await rig.store.createTask("甲", under: top.id), during = try await rig.store.createTask("乙", under: top.id)
        let rest = try await rig.store.createTask("丙", under: top.id)
        try await rig.remoteMac().update(sessionID: "remote-1", state: .thinking, title: "丙", turnStartedAt: .now)
        try await rig.store.linkCard(rest.id, toSession: "remote-1")
        let workspace = Workspace(services: rig.services)
        try await workspace.complete(first.id)
        try await eventually("重来那一轮停在模型那里") { rig.skipBackoff(); return gate.waiting > 0 }
        try await workspace.complete(during.id)
        gate.openForever()
        try await rig.message(.cue, containing: "登录页那边歇下了")
        try await rig.roundDone()
        try await rig.reconciled()
        let told = rig.rounds.flatMap(\.sent).flatMap { $0.split(separator: "\n") }.filter { $0.contains("[完成]") && $0.contains("乙") }
        #expect(told.count == 1, "\(told)")
        await rig.stop()
    }

    @Test func 你点完成整件任务_Cue不醒() async throws {
        let rig = try await Rig()
        try await rig.settleTask(titled: "修好登录页")
        try await rig.message(.cue, containing: "登录页那边歇下了")
        try await rig.roundDone()
        let task = try #require(try await rig.store.cueBoard().tasks.first?.task)
        try await Workspace(services: rig.services).complete(task.id)
        #expect(try await rig.store.card(task.id)?.status == .done)
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        let hello = try #require(rig.rounds.last { $0.wake == .message })
        #expect(hello.sent.joined().contains("变化（上次醒来之后）：无"), "\(hello.sent)")
        #expect(!rig.rounds.contains { $0.sent.joined().contains("[完成]") })
        await rig.stop()
    }

    /// 会话对 Cue 说的，看过它的那一轮做成了才算说到
    @Test func 会话告诉Cue的_那一轮没成_重来的一轮还看得到_说到了不再说() async throws {
        let rig = try await Rig()
        let refused = Mutex(false)
        rig.model.server.on({ $0.prompt.contains("分支合进主干了") }) { _ in
            refused.withLock({ defer { $0 = true }; return !$0 }) ? .fail("bad things happened") : .say("")
        }
        try await rig.remoteMac().update(sessionID: "far", state: .thinking, title: "远处的活", turnStartedAt: .now)
        _ = try await rig.store.tellCue("分支合进主干了", from: "far", asking: false)
        func told() -> Int { rig.rounds.count { $0.sent.joined().contains("分支合进主干了") } }
        try await eventually("重来的一轮看到了") {
            rig.skipBackoff()
            return told() == 2
        }
        try await rig.reconciled()
        try await eventually("Cue 空闲") { rig.services.cue.keeper?.snapshot.state == .idle }
        #expect(told() == 2)
        await rig.stop()
    }
}
#endif
