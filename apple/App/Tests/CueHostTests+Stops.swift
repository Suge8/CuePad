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

    /// Cue 在自己醒来的那一轮里做的事：`lateUndelivered` 是工具没等到结果、随后才报没送到。
    enum OwnDoing: Sendable, CaseIterable { case undelivered, lateUndelivered, stop, start, end, tier }

    @Test(arguments: OwnDoing.allCases)
    func Cue醒来自己做的事_随后次次出错_重来一次就停下_有新变化照样醒(_ doing: OwnDoing) async throws {
        let late = doing == .lateUndelivered
        let rig = try await Rig(timing: {
            $0.retryWake = .seconds(120)
            if late { $0.sayWait = 0.05 }
        })
        rig.app.host.openFailure = "会话已关闭"
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { request in
            guard request.step == 0 else { return .fail("bad things happened") }
            return switch doing {
            case .undelivered, .lateUndelivered: .call("task", ["action": "say", "task": "远处的活", "text": "接着做下一步"])
            case .stop: .call("task", ["action": "stop", "session": "far"])
            case .start: .call("task", ["action": "start", "task": "开新活"])
            case .end: .call("task", ["action": "done", "session": "far"])
            case .tier: .call("task", ["action": "tier", "session": "deploy", "tier": "full"])
            }
        }
        let (task, mac) = try await running(rig)
        if doing == .start { _ = try await rig.store.createTask("开新活", in: try #require(try await rig.store.projects().first { $0.name == "演示" }).id) }
        if doing == .end {
            try await rig.store.completeTask(task)
            try await mac.update(sessionID: "far", state: .settled)
            try await rig.answered("far")
        }
        let macB = DeliveryExecutor(store: rig.store, hostID: "mac-b", onIssue: { Issue.record("\($0)") }) { _, _ in
            if late { try? await Task.sleep(for: .milliseconds(150)) }
            return .failed(.verbatim("会话已关闭"))
        }
        try await macB.start()
        func failed(_ count: Int) async throws -> Bool {
            guard doing != .tier else { return true }
            return try await rig.store.deliveryRequests().count { $0.isFromCue && $0.failure != nil } >= count
        }
        if [.undelivered, .lateUndelivered].contains(doing) {
            try await mac.update(sessionID: "far", state: .settled)
            try await rig.answered("far")
        } else {
            try await asks(rig)
        }
        try await eventually("醒来的那一轮没成") { try await failed(1) && rig.finished.rounds.count >= 1 }
        try await rig.reconciled()
        #expect(rig.rounds.count == 1, "没到重来的时候就又醒了")
        rig.skipBackoff()
        try await eventually("重来的那一轮也没成") { try await failed(2) && rig.finished.rounds.count >= 2 }
        try await rig.reconciled()
        #expect(rig.rounds.count == 2, "没有新变化又醒了")
        #expect(rig.rounds.allSatisfy { $0.failure != nil && $0.calls.count { $0.name == "task" } >= 1 })
        if doing != .tier { #expect(rig.rounds[1].sent.joined().contains("会话已关闭"), "上一轮没办成的，重来时告诉它：\(rig.rounds[1].sent)") }

        await nextMillisecond()
        try await asks(rig)
        try await eventually("又停下来问，照样醒") { rig.rounds.count > 2 }
        await macB.stop()
        await rig.stop()
    }

    @Test func 叫停没办成_工具当场说过了_不再为它醒一次() async throws {
        let rig = try await Rig()
        rig.model.server.on("把远处的活停下", .call("task", ["action": "stop", "session": "far"]), .say("没停成"))
        _ = try await running(rig)
        let macB = DeliveryExecutor(store: rig.store, hostID: "mac-b", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(.verbatim("会话已关闭")) }
        try await macB.start()
        try await rig.say("把远处的活停下")
        try await rig.message(.cue, containing: "没停成")
        try await rig.roundDone()
        try await rig.reconciled()
        #expect(rig.rounds.first?.calls.first?.result?.contains("会话已关闭") == true)
        #expect(rig.rounds.count == 1, "\(rig.rounds.last?.sent ?? [])")
        await macB.stop()
        await rig.stop()
    }

    @Test func 子代理早已停住_主会话后来才等它也报_同一次停住只报一遍() async throws {
        let rig = try await Rig()
        let (_, mac) = try await running(rig)
        let now = rig.clock.now
        func waits(_ state: WorkState, quiet: TimeInterval) async throws {
            let ui = SubagentState(
                name: "ui", role: "工程师", phase: .known(.running), action: "swift test", startedAt: now - 7200, progressAt: now - SessionState.stallAfter - quiet)
            try await mac.update(sessionID: "far", state: state, title: "远处的活", subagents: [ui])
            try await rig.reconciled()
            try await rig.roundDone()
        }
        func told() -> Int { rig.rounds.flatMap(\.sent).count { $0.contains("[等子代理") } }
        func chat(_ text: String) async throws {
            try await rig.say(text)
            try await rig.message(.cue, containing: "收到：\(text)")
            try await rig.roundDone()
        }
        try await waits(.thinking, quiet: 60)
        try await chat("第一句")
        #expect(told() == 0)
        try await waits(.delegating, quiet: 60)
        #expect(told() == 1, "主会话开始等时它早就停住了")
        try await waits(.thinking, quiet: 60)
        try await chat("第二句")
        try await waits(.delegating, quiet: 60)
        try await chat("第三句")
        #expect(told() == 1, "回来接着等，停住的还是那一次")
        try await waits(.delegating, quiet: 30)
        #expect(told() == 2, "动过之后又停住")
        await rig.stop()
    }

    /// `due`：较活跃的那个做完时，余下的还有几秒算停住；负数是早已停住。
    @Test(arguments: [-600.0, 30])
    func 较活跃的子代理先做完_余下的一到停住就醒(due: TimeInterval) async throws {
        let rig = try await Rig()
        let (_, mac) = try await running(rig)
        let now = rig.clock.now
        func agent(_ name: String, _ phase: SubagentPhase, due: TimeInterval) -> SubagentState {
            SubagentState(
                name: name, role: "工程师", phase: .known(phase), action: "swift test", startedAt: now - 7200, progressAt: now + due - SessionState.stallAfter)
        }
        try await mac.update(sessionID: "far", state: .delegating, subagents: [agent("ui", .running, due: due), agent("api", .running, due: 900)])
        await quietPeriod(.milliseconds(500))
        try await rig.reconciled()
        try await mac.update(sessionID: "far", state: .delegating, subagents: [agent("ui", .running, due: due), agent("api", .done, due: 900)])
        await quietPeriod(.milliseconds(500))
        if due > 0 {
            #expect(rig.rounds.isEmpty)
            rig.jump(to: now + due)
        }
        try await eventually("为余下那个醒来") { rig.rounds.flatMap(\.sent).contains { $0.contains("[等子代理") && $0.contains("ui：swift test") } }
        await rig.stop()
    }

    /// 定时那轮叫停不成、随后出错；它没办成的又叫醒 Cue，那一轮做成了。
    @Test func 定时那轮次次出错_别的轮做成也只让它提前重来一次() async throws {
        let rig = try await Rig(timing: { ($0.retryWake, $0.slowRestarts) = (.seconds(120), [.seconds(3600)]) })
        _ = try await running(rig)
        let macB = DeliveryExecutor(store: rig.store, hostID: "mac-b", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(.verbatim("会话已关闭")) }
        try await macB.start()
        rig.model.server.on({ $0.prompt.contains("醒来：定时到点") }) {
            $0.step == 0 ? .call("task", ["action": "stop", "session": "far"]) : .fail("bad things happened")
        }
        _ = try await rig.store.noteCueLine("到点停下远处的活", source: .you, remindAt: .now)
        func scheduled() -> Int { rig.finished.rounds.count { if case .schedule = $0.wake { true } else { false } } }
        try await eventually("提前重来过一次，它没办成的又告诉了 Cue") { scheduled() == 2 && rig.finished.rounds.last?.wake.isSessionActivity == true }
        try await rig.reconciled()
        #expect(rig.rounds.count == 4 && scheduled() == 2, "\(rig.rounds.map(\.wake))")
        rig.skipBackoff()
        try await eventually("到点照样重来") { scheduled() == 3 }
        await macB.stop()
        await rig.stop()
    }

    @Test func 定时提前过一次又没成_换了模型_答上话就补() async throws {
        let rig = try await Rig(timing: { ($0.retryWake, $0.slowRestarts) = (.seconds(120), [.seconds(3600)]) })
        rig.model.server.on({ $0.prompt.contains("醒来：定时到点") && $0.model != "fake-model-2" }) { _ in .fail("bad things happened") }
        _ = try await rig.store.noteCueLine("核对发布结果", source: .you, remindAt: .now)
        func scheduled() -> [CueRound] { rig.finished.rounds.filter { if case .schedule = $0.wake { true } else { false } } }
        try await eventually("定时没成") { scheduled().count == 1 }
        try await rig.say("你好")
        try await eventually("提前重来也没成") { scheduled().count == 2 }
        try await rig.chose(model: "fake/fake-model-2", effort: .high)
        try await rig.say("换好了吗")
        try await eventually("补上了") { scheduled().count == 3 }
        #expect(scheduled().map { $0.failure == nil } == [false, false, true])
        await rig.stop()
    }

    @Test func 旧版存的进度照样读得出_不重新打招呼() async throws {
        let rig = try await Rig()
        _ = try await rig.store.createTask("整理周报")
        let keeper = try #require(rig.services.cue.keeper), file = rig.app.directory.appending(path: "Library/Cue/keeper.json")
        await rig.services.cue.stop()()
        var progress = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        progress["marks"] = ["sessions": 3, "tasks": 5, "stalls": 788_000_000.25]
        try JSONSerialization.data(withJSONObject: progress).write(to: file)
        try await rig.services.updateCue { $0.name = "Cue 二号" }
        try await eventually("新的值班起来") { rig.services.cue.keeper.map { $0 !== keeper } == true }
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        try await rig.roundDone()
        try await rig.reconciled()
        #expect(!rig.rounds.contains { $0.wake == .enabled })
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
