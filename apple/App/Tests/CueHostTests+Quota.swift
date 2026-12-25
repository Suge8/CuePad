#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import CueTestSupport
import Darwin
import Foundation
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
}
#endif
