#if os(macOS)
@testable import CueStore
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad

/// 归 Cue 的会话停下来，就得有个去处：Cue 办了，或留给他。哪一轮没成、中间插进什么、谁先收了那件事，都不改这一条。
extension CueHostTests {
    private nonisolated static let quota = "You have hit your usage limit."

    @Test(arguments: [quota, "bad things happened"])
    func 会话问你那一轮没成_你接着说的话先做成_那一问仍有去处(failure: String) async throws {
        let rig = try await Rig(timing: { ($0.slowRestarts, $0.retryWake) = ([.seconds(3600)], .seconds(3600)) })
        let refused = Mutex(false)
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { _ in
            refused.withLock({ defer { $0 = true }; return !$0 }) ? .fail(failure) : .say("")
        }
        try await asks(rig)
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("那一轮没成，排着重来") { keeper.snapshot.turn == nil && !keeper.snapshot.setbacks.isEmpty }
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        try await eventually("Cue 没管那一问，留给你了") { try await waits(rig) }
        await rig.stop()
    }

    @Test func Cue对会话说的没送到_又卡在额度_重试也不成就留给你() async throws {
        let rig = try await Rig(timing: { ($0.slowRestarts, $0.sayWait) = ([.seconds(60)], 1) })
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) {
            $0.step == 0 && !$0.prompt.contains("发送失败") ? .call("task", ["action": "say", "session": "far", "text": "接着做下一步"]) : .fail(Self.quota)
        }
        let (_, mac) = try await running(rig)
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("卡在额度上") { keeper.snapshot.state == .stalled }
        #expect(try await rig.store.cueState()?.left.isEmpty == true)
        for request in try await rig.store.deliveryRequests(toSession: "far") { try await rig.store.finishDelivery(request, .failed(ShownText("没送到")), at: .now) }
        try await eventually("留给你了") {
            rig.skipBackoff()
            return try await rig.store.sessionsAwaitingReply().contains { $0.sessionID == "far" }
        }
        await rig.stop()
    }

    @Test func 卡在会话动静上重试也没成_之后停下的当场留给你() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { _ in .fail(Self.quota) }
        let (_, mac) = try await running(rig)
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        try await eventually("重试也没成，先停下的留给你") {
            rig.skipBackoff()
            return try await rig.store.sessionsAwaitingReply().contains { $0.sessionID == "far" }
        }
        try await asks(rig)
        try await eventually("后停下的不等下一次重试") { try await waits(rig) }
        await rig.stop()
    }

    @Test func Cue收回的那一停_不再叫醒它也不回到等你() async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { _ in .say("") }
        rig.model.server.on("那条不用我回了", .call("task", ["action": "take", "session": "far"]), .say("收回了"))
        let (_, mac) = try await running(rig)
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        try await eventually("Cue 没管，留给你了") { try await rig.store.sessionsAwaitingReply().map(\.sessionID) == ["far"] }
        try await idle(rig)
        let woke = rig.rounds.count
        try await rig.say("那条不用我回了")
        try await rig.message(.cue, containing: "收回了")
        try await idle(rig)
        #expect(try await rig.store.sessionsAwaitingReply().isEmpty)
        #expect(rig.rounds.count == woke + 1, "收回的又叫醒 Cue")
        await rig.stop()
    }

    /// 两问排在一起，答完头一句接着就是第二句，停下的时刻不变。
    @Test func 会话一次问两句_Cue答完头一句_第二句照样由它答() async throws {
        let rig = try await Rig(timing: { $0.sayWait = 1 })
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { request in
            guard request.step == 0, let tag = request.prompt.firstMatch(of: /\[问题 ([^\]]+)\]/)?.1 else { return .say("") }
            return .call("task", ["action": "say", "session": "far", "question": String(tag), "text": "是"])
        }
        let (_, mac) = try await running(rig)
        let since = Date.now
        func asks(_ prompt: String) async throws {
            try await mac.update(
                sessionID: "far", state: .waitingForUser, question: Question(promptID: prompt, kind: .confirm, text: "允许运行吗？"),
                times: SessionTimes(stateSince: since, busySince: since))
        }
        func answered(_ prompt: String) async throws -> DeliveryRequest? {
            try await rig.store.deliveryRequests(toSession: "far").first { $0.answer?.promptID == prompt }
        }
        try await asks("p-1")
        try await eventually("答了头一句") { try await answered("p-1") != nil }
        try await rig.store.finishDelivery(try #require(try await answered("p-1")), .succeeded, at: .now)
        try await asks("p-2")
        try await eventually("第二句也由它答") { try await answered("p-2") != nil }
        #expect(try await rig.store.cueState()?.left.isEmpty == true, "第二句它还没看就留给了你")
        await rig.stop()
    }

    @Test func 停用那一阵停下的_重新启用后_问着的叫醒Cue_歇下的不叫() async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { _ in .say("") }
        let (_, mac) = try await running(rig)
        try await rig.services.updateCue { $0.enabledAt = nil }
        try await eventually("值班停下") { rig.services.cue.keeper == nil }
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        try await asks(rig)
        await nextMillisecond()
        try await rig.services.updateCue { $0.enabledAt = .now }
        try await eventually("那一问有了去处") { try await waits(rig) }
        try await idle(rig)
        let stirred = rig.rounds.flatMap { round -> [CueStir] in if case .sessionActivity(let stirs) = round.wake { stirs } else { [] } }
        #expect(stirred.map(\.session) == ["deploy"], "早就歇下的又叫醒 Cue")
        await rig.stop()
    }

    enum OwnDoing: Sendable, CaseIterable { case undelivered, tier }

    @Test(arguments: OwnDoing.allCases)
    func Cue醒来自己换了档或没说进去_随后次次出错_重来一次就停下_有新变化照样醒(_ doing: OwnDoing) async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { request in
            guard request.step == 0 else { return .fail("bad things happened") }
            return switch doing {
            case .undelivered: .call("task", ["action": "say", "task": "远处的活", "text": "接着做下一步"])
            case .tier: .call("task", ["action": "tier", "session": "far", "tier": "full"])
            }
        }
        let macB = DeliveryExecutor(store: rig.store, hostID: "mac-b", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(.verbatim("会话已关闭")) }
        try await macB.start()
        let (_, mac) = try await running(rig)
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        try await eventually("重来的那一轮也没成") { rig.skipBackoff(); return rig.finished.rounds.count >= 2 }
        try await rig.reconciled()
        #expect(rig.rounds.count == 2, "没有新变化又醒了")
        #expect(rig.rounds.allSatisfy { $0.failure != nil && $0.calls.count { $0.name == "task" } >= 1 })

        await nextMillisecond()
        try await mac.update(sessionID: "far", state: .thinking, title: "远处的活", turnStartedAt: .now)
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far", reply: "又做完一段")
        try await eventually("又停下一次，照样醒") { rig.rounds.count > 2 }
        await macB.stop()
        await rig.stop()
    }

    /// 交给 Cue 全权、绑着「远处的活」的会话 far 正在另一台 Mac 上干活。
    private func running(_ rig: Rig) async throws -> (task: UUID, mac: StateRecorder) {
        let project = try #require(try await rig.store.projects().first { $0.name == "演示" })
        let task = try await rig.store.createTask("远处的活", in: project.id).id
        let mac = try await rig.remoteMac()
        try await mac.update(sessionID: "far", state: .thinking, title: "远处的活", turnStartedAt: .now)
        try await rig.store.linkCard(task, toSession: "far")
        try await rig.store.setTier(.full, of: "far")
        return (task, mac)
    }

    /// 交给 Cue 全权的会话 deploy 停下来问一句。
    private func asks(_ rig: Rig) async throws {
        let mac = try await rig.app.runtimeRecorder(on: TestApp.hostID)
        try await mac.update(sessionID: "deploy", state: .thinking, title: "上线", turnStartedAt: .now)
        try await rig.store.setTier(.full, of: "deploy")
        try await mac.update(sessionID: "deploy", state: .waitingForUser, question: Question(promptID: "p-1", kind: .confirm, text: "现在上线吗？"))
    }

    private func waits(_ rig: Rig) async throws -> Bool { try await rig.store.cueTally().waiting.contains { $0.session.sessionID == "deploy" } }

    private func idle(_ rig: Rig) async throws {
        try await rig.reconciled()
        try await eventually("Cue 空闲") { rig.services.cue.keeper?.snapshot.state == .idle }
    }
}
#endif
