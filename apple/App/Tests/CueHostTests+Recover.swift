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
    @Test func 起不来后隔一阵自己再试_起好了说又能干活了() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(60)] })
        let first = try #require(rig.brainPIDs.first)
        rig.launches.set(open: false)
        let before = rig.launches.attempts
        kill(first, SIGKILL)
        try await rig.message(.cue, containing: "我起不来了", skippingBackoff: true)
        try await eventually("此刻是出错") { try await rig.store.cueState()?.state == .known(.error) }
        try await eventually("转慢的之后还在试") {
            rig.skipBackoff()
            return rig.launches.attempts >= before + 6
        }
        try await eventually("健康是等着重起") { rig.health?.phase == .restarting && rig.health?.nextRetry != nil }
        rig.launches.set(open: true)
        try await eventually("自己起好了") {
            rig.skipBackoff()
            return rig.health?.phase == .running
        }
        #expect(try await rig.count("又能干活了") == 0)
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        try await rig.message(.cue, containing: "又能干活了")
        #expect(try await rig.count("我起不来了") == 1)
        #expect(try await rig.count("又能干活了") == 1)
        try await eventually("健康是值班中") { rig.health?.phase == .running }
        await rig.stop()
    }

    @Test func 回你的这一轮既没说话也没调工具_算出错答你_值班空闲不欠着() async throws {
        let rig = try await Rig()
        let said = try await rig.store.addCueMessage(.you, text: "请什么都别说").id
        let answer = try await rig.message(.cue, containing: "这一轮出错了")
        #expect(answer.text.contains("没有给出回答") && answer.answeredRequests == [said], "\(answer)")
        try await rig.reconciled()
        let keeper = try #require(rig.services.cue.keeper)
        #expect(keeper.snapshot.state == .idle)
        #expect(try await rig.store.cueMessagesUnanswered().isEmpty)
        #expect(try await rig.store.cueMessagesToDeliver().isEmpty)
        await rig.stop()
    }

    @Test func 提供方每句都不认_每句话各有一条出错的答复() async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.model == "fake-model-2" }) { _ in .fail("Invalid request: the conversation could not be processed.", status: 400) }
        try await rig.services.updateCue { $0.model = "fake/fake-model-2" }
        for text in ["在吗", "还在吗", "第三句"] {
            let said = try await rig.store.addCueMessage(.you, text: text).id
            try await eventually("「\(text)」有出错的答复") {
                try await rig.store.cueMessages().contains { $0.author == .known(.cue) && $0.text.contains("这一轮出错了") && $0.answeredRequests?.contains(said) == true }
            }
        }
        await rig.stop()
    }

    @Test func 回你的这一轮只读了个文件就不说话_算出错答你() async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("进展怎么样") }) { $0.step == 0 ? .call("read", ["path": "/nonexistent/progress.md"]) : .say("") }
        let said = try await rig.store.addCueMessage(.you, text: "进展怎么样").id
        let answer = try await rig.message(.cue, containing: "这一轮出错了")
        #expect(answer.text.contains("没有给出回答") && answer.answeredRequests == [said], "\(answer)")
        try await rig.reconciled()
        #expect(try await rig.store.cueMessagesUnanswered().isEmpty)
        await rig.stop()
    }

    @Test func 回你的这一轮只顺手记了一笔自己的记忆就不说话_算出错答你() async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("进展怎么样") }) { $0.step == 0 ? .call("memory", ["action": "note", "text": "登录页的测试要先起模拟器"]) : .say("") }
        let said = try await rig.store.addCueMessage(.you, text: "进展怎么样").id
        let answer = try await rig.message(.cue, containing: "这一轮出错了")
        #expect(answer.text.contains("没有给出回答") && answer.answeredRequests == [said], "\(answer)")
        #expect(try await rig.store.cueMemory().lines.contains { $0.text.contains("登录页的测试") })
        await rig.stop()
    }

    @Test func 只做了你看得到的事不说话的一轮_算答了_值班重启后不再做一遍() async throws {
        let rig = try await Rig()
        rig.model.server.on({ $0.prompt.contains("只调工具") }) { $0.step == 0 ? .call("memory", ["action": "note", "text": "他喜欢安静", "his": true]) : .say("") }
        func settled() async throws -> Bool {
            guard rig.services.cue.keeper?.snapshot.state == .idle, try await rig.store.cueMessagesToDeliver().isEmpty else { return false }
            return try await rig.store.cueMessagesUnanswered().isEmpty
        }
        _ = try await rig.store.addCueMessage(.you, text: "只调工具别说话")
        try await eventually("这一轮做完、这句算答了") { try await settled() }
        let asked = rig.model.server.requests.count { $0.prompt.contains("只调工具") }

        try await rig.services.updateCue { $0.hostID = "mac-b" }
        try await eventually("这台的值班停下") { rig.services.cue.keeper == nil }
        let here = TestApp.hostID
        try await rig.services.updateCue { $0.hostID = here }
        try await eventually("这台的值班重新起来") { rig.services.cue.keeper != nil }
        try await rig.reconciled()
        try await eventually("新值班对完账") { try await settled() }
        #expect(rig.model.server.requests.count { $0.prompt.contains("只调工具") } == asked)
        #expect(try await rig.count("这一轮出错了") == 0)
        await rig.stop()
    }

    @Test func 恢复之后额度又用完落在你的话上_当场告诉你() async throws {
        let rig = try await Rig()
        try await rig.store.recordMacAgents(host: TestApp.hostID, name: "测试 Mac", [MacAgent(kind: .pi, model: nil, models: [])])
        rig.model.blockQuota(times: 1, containing: "定时到点")
        _ = try await rig.store.noteCueLine("第一次额度", source: .you, remindAt: rig.clock.now)
        try await rig.message(.cue, containing: "又能干活了", skippingBackoff: true)
        #expect(try await rig.count("达到用量限制") == 1)

        rig.model.blockQuota(times: 1, containing: "在吗")
        let said = try await rig.store.addCueMessage(.you, text: "在吗").id
        try await eventually("不等重试就告诉你额度又用完了") { try await rig.count("达到用量限制") == 2 }
        try await rig.message(.cue, containing: "收到：在吗", skippingBackoff: true)
        #expect(try await rig.store.cueMessagesUnanswered().contains(said) == false)
        await rig.stop()
    }

    @Test func 插话进一轮_那一轮随后出错_两句都有答复() async throws {
        let rig = try await Rig()
        let gate = rig.model.server.gate()
        rig.model.server.on({ $0.prompt.contains("先慢后错") }) { _ in .held(gate, then: .fail("bad things happened")) }
        let first = try await rig.store.addCueMessage(.you, text: "先慢后错").id
        try await eventually("请求卡住了") { gate.waiting > 0 }
        let second = try await rig.store.addCueMessage(.you, text: "插一句").id
        try await eventually("插话交给了大脑") { try await rig.store.cueMessagesToDeliver().isEmpty }
        gate.openForever()
        for said in [first, second] {
            try await eventually("两句都有答复") { rig.skipBackoff(); return try await !rig.store.cueMessagesUnanswered().contains(said) }
            #expect(try await rig.store.cueMessages().contains { $0.author == .known(.cue) && $0.answeredRequests?.contains(said) == true })
        }
        await rig.stop()
    }

    @Test func 起不来时你发消息_马上再试() async throws {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(3600)] })
        let first = try #require(rig.brainPIDs.first)
        rig.launches.set(open: false)
        kill(first, SIGKILL)
        try await rig.message(.cue, containing: "我起不来了")
        rig.launches.set(open: true)
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        await rig.stop()
    }

    @Test func 一轮挂住没动静_看门狗重起_你的话重新交出() async throws {
        let silence = Duration.seconds(60)
        let rig = try await Rig(timing: { $0.silence = silence })
        let first = try #require(rig.brainPIDs.first)
        try await rig.say("请慢慢想")
        try await eventually("请求挂在模型那里") { rig.model.hanging }
        try await stalled(rig, first, silence: silence)
        try await rig.message(.cue, containing: "收到：请慢慢想")
        await rig.stop()
    }

    @Test func Mac睡着时一轮在跑_醒来不当成卡住() async throws {
        let silence = Duration.seconds(60)
        let rig = try await Rig(timing: { $0.silence = silence })
        let first = try #require(rig.brainPIDs.first)
        try await rig.say("请慢慢想")
        try await eventually("请求挂在模型那里") { rig.model.hanging }
        rig.jump(by: .seconds(120), asleep: true)
        try await rig.reconciled()
        #expect(rig.brainPIDs == [first])
        #expect(try await rig.count("收到：请慢慢想") == 0)
        try await stalled(rig, first, silence: silence)
        try await rig.message(.cue, containing: "收到：请慢慢想")
        await rig.stop()
    }

    private func stalled(_ rig: Rig, _ brain: pid_t, silence: Duration) async throws {
        try await eventually("看门狗停掉挂住的大脑") {
            guard rig.brainPIDs.contains(brain) else { return true }
            rig.jump(by: silence)
            try await rig.reconciled()
            return !rig.brainPIDs.contains(brain)
        }
    }

    @Test func 工具服务没了_这一轮做完换个班次() async throws {
        let rig = try await Rig()
        let brain = try #require(rig.brainPIDs.first), tools = try #require(rig.toolServerPIDs.first)
        kill(tools, SIGKILL)
        try await rig.say("请提醒我一句")
        try await eventually("换了个班次") { rig.brainPIDs.count == 1 && !rig.brainPIDs.contains(brain) }
        try await rig.say("请提醒我一句")
        try await rig.message(.cue, containing: "记得推送")
        await rig.stop()
    }

    @Test func 缓存还热时趁热巡视一次() async throws {
        let warm = Duration.seconds(60)
        let rig = try await Rig(
            cacheLifetime: .seconds(600), timing: { ($0.warmPatrolAfter, $0.cacheMargin) = (warm, .seconds(60)) }, prepare: Rig.handOverWork)
        try await rig.message(.cue, containing: "我看了一眼")
        try await rig.say("你好")
        try await rig.message(.cue, containing: "收到：你好")
        let lastYou = try #require(try await rig.store.cueLastYou()?.said)
        rig.jump(to: lastYou + warm.seconds - 1)
        try await rig.reconciled()
        #expect(try await rig.count("巡视了一圈") == 0)
        rig.jump(to: lastYou + warm.seconds)
        try await rig.message(.cue, containing: "巡视了一圈")
        try await eventually("巡视的这一轮做完") { try await rig.store.cueState()?.state == .known(.settled) }
        rig.jump(by: warm)
        try await rig.reconciled()
        #expect(try await rig.count("巡视了一圈") == 1)
        await rig.stop()
    }
}
#endif
