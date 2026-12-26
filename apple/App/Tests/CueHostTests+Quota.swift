#if os(macOS)
import CueAgent
import CueBridge
@testable import CueStore
import CueTestSupport
import Darwin
import Foundation
import Synchronization
import Testing
@testable import CuePad

extension CueHostTests {
    @Test func 额度用完又没得换_慢速周期重来直到做完() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(60)] })
        rig.model.blockQuota(times: 3)
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好", skippingBackoff: true)
        #expect(rig.model.errors == 3)
        #expect(try await rig.count("收到：你好") == 1)
        #expect(try await rig.count("达到用量限制") == 1)
        await rig.stop()
    }

    @Test func 额度卡住时新变化不催重来_你的一轮做完就接着做定时() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        try await rig.store.setTier(.full, of: "remote-retry")
        let remote = StateRecorder(store: rig.store, hostID: "mac-b")
        try await remote.update(sessionID: "remote-retry", state: .thinking, title: "旁边的工作", turnStartedAt: .now)
        rig.model.blockQuota(times: 1)
        let reminder = try await rig.store.noteCueLine("核对发布结果", source: .you, remindAt: .now)
        try await rig.message(.cue, containing: "达到用量限制")
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("一次性定时出错，正在等慢速重试") { keeper.snapshot.state == .stalled }
        #expect(try await rig.store.cueLine(reminder.id)?.deletedAt == nil, "没做完的定时还欠着")
        try await remote.update(sessionID: "remote-retry", state: .settled)
        try await rig.answered("remote-retry")
        try await rig.reconciled()
        #expect(rig.model.errors == 1 && keeper.snapshot.turn == nil)
        #expect(try await rig.count("定时到点") == 0)
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        let done = try await rig.message(.cue, containing: "定时到点：\(reminder.id.uuidString.lowercased()) 核对发布结果")
        #expect(done.text.contains("一次"))
        #expect(rig.model.errors == 1)
        try await eventually("承接原定时的一轮完成") {
            rig.rounds.contains { round in
                guard case .schedule(let fires) = round.wake else { return false }
                return fires.contains { $0.line == reminder.id } && round.finishedAt != nil && round.failure == nil
            }
        }
        try await eventually("做完才消费") { try await rig.store.cueLine(reminder.id)?.deletedAt != nil }
        await rig.stop()
    }

    @Test func 持续重试期间新定时不先消费_两项失败都能恢复() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(60)] })
        rig.model.blockQuota(times: 1)
        let first = try await rig.store.noteCueLine("核对发布结果 A", source: .you, remindAt: .now)
        let keeper = try #require(rig.services.cue.keeper)
        func waiting(_ id: UUID) -> Bool {
            let snapshot = keeper.snapshot
            guard snapshot.state == .stalled else { return false }
            return snapshot.setbacks.contains { held in
                guard case .schedule(let fires) = held.wake else { return false }
                return fires.contains { $0.line == id }
            }
        }
        try await eventually("A 失败后等待重试") { waiting(first.id) }
        let second = try await rig.store.noteCueLine("核对发布结果 B", source: .you, remindAt: .now)
        rig.model.blockQuota(times: 1, containing: "醒来：定时到点\n- \(second.id.uuidString.lowercased()) 核对发布结果 B")
        try await rig.reconciled()
        #expect(try await rig.store.cueLine(second.id)?.deletedAt == nil)
        #expect(try await rig.store.dueCueSchedules(at: rig.clock.now).contains { $0.id == second.id })
        try await rig.message(.cue, containing: "定时到点：\(first.id.uuidString.lowercased()) 核对发布结果 A", skippingBackoff: true)
        try await eventually("B 随后失败，也等着持续重试") { waiting(second.id) }
        try await rig.message(.cue, containing: "定时到点：\(second.id.uuidString.lowercased()) 核对发布结果 B", skippingBackoff: true)
        try await eventually("两个定时各自完成") {
            [first.id, second.id].allSatisfy { id in
                rig.rounds.contains { round in
                    guard case .schedule(let fires) = round.wake else { return false }
                    return fires.contains { $0.line == id } && round.finishedAt != nil && round.failure == nil
                }
            }
        }
        #expect(rig.model.errors == 2)
        await rig.stop()
    }

    @Test(arguments: [false, true])
    func 额度卡住时重启或换手_卡着的定时与你那句话接着做_各答一次(_ elsewhere: Bool) async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        rig.model.blockQuota(times: 2)
        let reminder = try await rig.store.noteCueLine("核对发布结果", source: .you, remindAt: .now)
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("定时卡住") { keeper.snapshot.state == .stalled }
        try await rig.say("帮我核对发布清单")
        try await eventually("你那句也卡住") { keeper.snapshot.state == .stalled && keeper.snapshot.setbacks.contains { $0.wake == .message } }
        #expect(rig.model.errors == 2)
        #expect(try await rig.store.cueLine(reminder.id)?.deletedAt == nil)
        #expect(try await rig.store.cueMessages().first { $0.text == "帮我核对发布清单" }?.deliveredAt == nil)

        await rig.services.cue.stop()()
        if elsewhere { try FileManager.default.removeItem(at: rig.app.directory.appending(path: "Library/Cue/keeper.json")) }
        _ = try await rig.services.updateCue { $0.name = "Cue 二号" }
        try await eventually("新的值班起来") { rig.services.cue.keeper.map { $0 !== keeper } == true }

        let fired = "定时到点：\(reminder.id.uuidString.lowercased()) 核对发布结果"
        try await rig.message(.cue, containing: fired)
        try await rig.message(.cue, containing: "收到：帮我核对发布清单")
        try await eventually("都做完了") { rig.services.cue.keeper?.snapshot.state == .idle }
        try await rig.reconciled()
        #expect(try await rig.count(fired) == 1)
        #expect(try await rig.count("收到：帮我核对发布清单") == 1, "你那句只答一次")
        #expect(try await rig.count("达到用量限制") == 1)
        #expect(rig.model.errors == 2)
        #expect(try await rig.store.cueLine(reminder.id)?.deletedAt != nil)
        await rig.stop()
    }

    @Test func 额度卡住时会话停下来问_当场进等你推一次_重试几遍都不闪() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(60)] })
        let store = rig.store, refused = Mutex((count: 0, open: false))
        rig.model.server.on({ $0.prompt.contains("你好") && !refused.withLock { $0.open } }) { _ in
            refused.withLock { $0.count += 1 }
            return .fail("You have hit your usage limit.")
        }
        let session = try await rig.app.runtimeRecorder(on: TestApp.hostID)
        try await session.update(sessionID: "deploy", state: .thinking, title: "上线", turnStartedAt: .now)
        try await store.setTier(.full, of: "deploy")
        try await rig.say("你好")
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("你那句卡在额度上") { keeper.snapshot.state == .stalled }

        try await session.update(sessionID: "deploy", state: .waitingForUser, question: Question(promptID: "p-1", kind: .confirm, text: "现在上线吗？"))
        func waits() async throws -> Bool { try await store.cueTally().waiting.contains { $0.session.sessionID == "deploy" } }
        try await eventually("问题进等你、推到手机") {
            guard try await waits() else { return false }
            return try await store.sessionState("deploy")?.notify == .alert(.waitingForUser)
        }

        let pushed = try await store.sessionState("deploy")?.modifiedAt
        let left = Task {
            for try await waits in store.observe({ try $0.cueTally().waiting.contains { $0.session.sessionID == "deploy" } }) where !waits { return true }
            return false
        }
        let before = refused.withLock { $0.count }
        try await eventually("又试了三遍都没成") {
            rig.skipBackoff()
            return refused.withLock { $0.count } >= before + 3
        }
        try await rig.reconciled()
        left.cancel()
        #expect(try await left.value == false, "重试时从等你里消失过")
        #expect(try await store.sessionState("deploy")?.modifiedAt == pushed, "又推了一遍")

        refused.withLock { $0.open = true }
        try await rig.message(.cue, containing: "收到：你好", skippingBackoff: true)
        try await rig.reconciled()
        #expect(try await waits(), "Cue 好了，已经交给你的仍归你")
        await rig.stop()
    }

    @Test(arguments: [true, false])
    func 会话叫醒的那一轮给过去处才卡在额度_重试几遍与好了之后都不留给你不重开(done: Bool) async throws {
        let rig = try await Rig(timing: { ($0.slowRestarts, $0.sayWait) = ([.seconds(60)], 1) })
        let store = rig.store, given = Mutex(false), refused = Mutex(0), open = Mutex(false)
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { request in
            if open.withLock({ $0 }) { return .say("") }
            guard request.step == 0, given.withLock({ defer { $0 = true }; return !$0 }) else {
                refused.withLock { $0 += 1 }
                return .fail("You have hit your usage limit.")
            }
            return .call("task", done ? ["action": "done", "task": "远处的活", "evidence": ["测试全过"]] : ["action": "say", "task": "远处的活", "text": "接着做下一步"])
        }
        let task = try await store.createTask("远处的活", in: try #require(try await store.projects().first { $0.name == "演示" }).id).id
        let mac = try await rig.remoteMac()
        try await mac.update(sessionID: "far", state: .thinking, title: "远处的活", turnStartedAt: .now)
        try await store.linkCard(task, toSession: "far")
        try await store.setTier(.full, of: "far")
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        let keeper = try #require(rig.services.cue.keeper)
        func untouched() async throws {
            try await rig.reconciled()
            #expect(try await store.card(task)?.status == (done ? .done : .inProgress))
            #expect(try await store.cueState()?.left.isEmpty == true, "Cue 已给了去处，又留给你")
            #expect(try await store.sessionState("far")?.notify == nil)
        }
        try await eventually("卡在额度上") { refused.withLock { $0 } == 1 && keeper.snapshot.turn == nil }
        try await untouched()
        for _ in 0..<2 {
            rig.skipBackoff()
            try await untouched()
        }
        open.withLock { $0 = true }
        try await eventually("Cue 好了") {
            rig.skipBackoff()
            return keeper.snapshot.state == .idle
        }
        try await untouched()
        await rig.stop()
    }

    @Test func 会话问你时那一轮卡在额度_重试的Cue来答_不先留给你() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(60)] })
        let store = rig.store, refused = Mutex(false)
        rig.model.server.on({ $0.prompt.contains("醒来：会话有动静") }) { request in
            if refused.withLock({ defer { $0 = true }; return !$0 }) { return .fail("You have hit your usage limit.") }
            guard request.step == 0, let tag = request.prompt.firstMatch(of: /\[问题 ([^\]]+)\]/)?.1 else { return .say("") }
            return .call("task", ["action": "say", "session": "deploy", "question": String(tag), "text": "是"])
        }
        let mac = try await rig.app.runtimeRecorder(on: TestApp.hostID)
        try await mac.update(sessionID: "deploy", state: .thinking, title: "上线", turnStartedAt: .now)
        try await store.setTier(.full, of: "deploy")
        try await mac.update(sessionID: "deploy", state: .waitingForUser, question: Question(promptID: "p-1", kind: .confirm, text: "现在上线吗？"))
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("卡在额度上") { keeper.snapshot.state == .stalled }
        try await rig.reconciled()
        #expect(try await store.cueTally().waiting.isEmpty, "重试的 Cue 会答，先留给了你")
        #expect(try await store.sessionState("deploy")?.notify == nil)
        rig.skipBackoff()
        try await eventually("Cue 答了那一问") { try await store.deliveryRequests(toSession: "deploy").contains { $0.mode == .known(.answer) } }
        #expect(try await store.cueState()?.left.isEmpty == true)
        await rig.stop()
    }

    @Test func 卡住时留给你的停_你删掉卡着的定时后不再叫Cue处理() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        let store = rig.store
        rig.model.blockQuota(times: 1)
        let reminder = try await store.noteCueLine("核对发布结果", source: .you, remindAt: .now)
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("定时卡在额度上") { keeper.snapshot.state == .stalled }
        let mac = try await rig.app.runtimeRecorder(on: TestApp.hostID)
        try await mac.update(sessionID: "deploy", state: .thinking, title: "上线", turnStartedAt: .now)
        try await store.setTier(.full, of: "deploy")
        try await mac.update(sessionID: "deploy", state: .waitingForUser, question: Question(promptID: "p-1", kind: .confirm, text: "现在上线吗？"))
        func waits() async throws -> Bool { try await store.cueTally().waiting.contains { $0.session.sessionID == "deploy" } }
        try await eventually("留给你了") { try await waits() }
        try await store.forgetCueLine(reminder.id)
        try await eventually("不再卡着") { keeper.snapshot.state != .stalled }
        try await rig.reconciled()
        try await eventually("Cue 空闲") { keeper.snapshot.state == .idle }
        #expect(rig.rounds.filter(\.wake.isSessionActivity).isEmpty, "留给你的又叫醒 Cue")
        #expect(try await waits())
        await rig.stop()
    }

    @Test func 卡住时请会话停下没停成_在跑的会话不推给你() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        let store = rig.store
        rig.model.blockQuota(times: 1)
        try await rig.say("你好")
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("卡在额度上") { keeper.snapshot.state == .stalled }
        let mac = try await rig.app.runtimeRecorder(on: TestApp.hostID)
        try await mac.update(sessionID: "busy", state: .thinking, title: "在跑的", turnStartedAt: .now)
        try await store.setTier(.full, of: "busy")
        let stop = try await store.requestStop(of: SendTarget(kind: .piSession, name: "在跑的", ref: "busy"), on: "mac-b", cue: true)
        try await store.finishDelivery(stop, .failed(ShownText("没停成")), at: .now)
        try await rig.reconciled()
        #expect(try await store.sessionState("busy")?.state == .known(.thinking))
        #expect(try await store.sessionState("busy")?.notify == nil, "在跑的会话推给了你")
        #expect(try await store.cueState()?.left.isEmpty == true)
        await rig.stop()
    }

    @Test(arguments: [false, true])
    func Cue收了还在跑的那件后卡在额度_会话干完歇下_不重开(step: Bool) async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        let store = rig.store
        rig.model.server.on("把这件收了", .call("task", ["action": "done", "task": "远处的活", "evidence": ["测试全过"]]), .fail("You have hit your usage limit."))
        let top = try await store.createTask(step ? "整件事" : "远处的活")
        let task = step ? try await store.createTask("远处的活", under: top.id) : top
        if step { _ = try await store.createTask("下一步", under: top.id) }
        let mac = try await rig.remoteMac()
        try await mac.update(sessionID: "far", state: .thinking, title: "远处的活", turnStartedAt: .now)
        try await store.linkCard(task.id, toSession: "far")
        try await store.setTier(.full, of: "far")
        try await rig.say("把这件收了")
        let keeper = try #require(rig.services.cue.keeper)
        try await eventually("卡在额度上") { keeper.snapshot.state == .stalled }
        #expect(try await store.card(task.id)?.status == .done)
        try await mac.update(sessionID: "far", state: .settled)
        try await rig.answered("far")
        try await rig.reconciled()
        #expect(try await store.card(task.id)?.status == .done, "收了的被重开")
        #expect(try await store.cueState()?.left.isEmpty == true)
        await rig.stop()
    }
}
#endif
