#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

extension RealClaudeHostTests {
    @Test func backgroundWorkKeepsTheSessionBusyUntilItsResultIsReportedBack() async throws {
        try await ClaudeTestbed.run(settings: ClaudeTestbed.backgroundSettings) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            testbed.playBackgroundWork()
            let start = Date()
            _ = try await testbed.bridge.send(SessionMessage(text: ClaudeTestbed.backgroundWork), to: id)
            try await testbed.finishBackgroundWork(id)
            try await testbed.expectSettledOnce(id, since: start, reply: "BG_DONE", roster: .done)
        }
    }

    @Test func aSubagentThatReportsEarlyAndRunsAgainSettlesTheSessionOnce() async throws {
        try await ClaudeTestbed.run(settings: ClaudeTestbed.backgroundSettings) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            testbed.playEarlyReport()
            let start = Date()
            _ = try await testbed.bridge.send(SessionMessage(text: ClaudeTestbed.earlyReport), to: id)
            try await testbed.finishEarlyReport(id)
            try await testbed.expectSettledOnce(id, since: start, reply: "NESTED_DONE", roster: .done, waits: 2)
        }
    }

    /// 审查（12-25）：后台子代理在等批准时主会话这一轮先说完，那条批准跟着没了，会话一直停在等子代理。
    @Test func aBackgroundSubagentsApprovalOutlivesTheMainTurn() async throws {
        try await ClaudeTestbed.run(settings: #"{"permissions": {"ask": ["Bash(touch:*)"]}}"#) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let gate = testbed.model.gate(), touched = testbed.work.appending(path: "sub.txt")
            testbed.on("MAIN-ASK") { request in
                if request.step == 0 { return .call("Agent", ["subagent_type": "general-purpose", "run_in_background": true, "description": "toucher", "prompt": "SUBTASK-TOUCH"]) }
                // 替身模型答不了 auto 模式的判定：头一次被拒，CuePad 换成逐条问再来一遍
                return request.results.last?.contains("Auto mode is unavailable") == true ? .say("REFUSED") : .held(gate, then: .say("LAUNCHED"))
            }
            testbed.on("SUBTASK-TOUCH") { $0.step == 0 ? .call("Bash", ["command": "touch '\(touched.path)'", "description": "touch"]) : .say("TOUCHED") }
            testbed.on("<task-notification>") { _ in .say("ALL DONE") }
            try await testbed.bridge.send(SessionMessage(text: "MAIN-ASK now"), to: id)
            try await eventually("子代理要批准") { testbed.bridge.session(id: id)?.question?.promptID != nil }
            let asked = try #require(testbed.bridge.session(id: id)?.question?.promptID)
            gate.open()
            try await eventually("主会话这一轮说完") { (try? testbed.transcript(testbed.bridge.session(id: id)?.sessionFile))?.recap.lastReply?.contains("LAUNCHED") == true }
            try await eventually("那条批准还等着") { testbed.bridge.session(id: id).map { $0.state == .waitingForUser && $0.question?.promptID == asked } == true }
            try await testbed.bridge.answer(.confirmed(true), to: asked, in: id)
            try await eventually("批了就跑") { FileManager.default.fileExists(atPath: touched.path) }
        }
    }

    /// 审查（12-25）：后台子代理在跑（或在等批准）时按停止，会话一直显示在思考，再说一句也交不出去。
    @Test(arguments: [true, false]) func stoppingWithABackgroundSubagentSettlesAndTakesTheNextMessage(asking: Bool) async throws {
        try await ClaudeTestbed.run(settings: #"{"permissions": {"ask": ["Bash(touch:*)"]}}"#) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let main = testbed.model.gate(), sub = testbed.model.gate()
            testbed.on("MAIN-ASK") { request in
                if request.step == 0 { return .call("Agent", ["subagent_type": "general-purpose", "run_in_background": true, "description": "toucher", "prompt": "SUBTASK-TOUCH"]) }
                return request.results.last?.contains("Auto mode is unavailable") == true ? .say("REFUSED") : .held(main, then: .say("LAUNCHED"))
            }
            let touch = FakeReply.call("Bash", ["command": "touch sub.txt", "description": "touch"])
            testbed.on("SUBTASK-TOUCH") { $0.step == 0 ? (asking ? touch : .held(sub, then: touch)) : .say("TOUCHED") }
            try await testbed.bridge.send(SessionMessage(text: "MAIN-ASK now"), to: id)
            // 等 CuePad 也读到子代理在跑：机器忙时它落后几条消息，按下的停止会落在前一轮上
            try await eventually(asking ? "要批准" : "子代理在跑") { testbed.bridge.session(id: id).map { asking ? $0.question != nil : !$0.subagents.isEmpty } == true }
            if !asking { try await sub.reached() }
            try await main.reached()
            try await testbed.bridge.abort(id)
            try await eventually("歇下，不留题") { testbed.bridge.session(id: id).map { $0.state == .settled && $0.question == nil } == true }
            try await takesTheNextMessage(testbed, id)
        }
    }

    /// 审查（12-25）：后台子代理先交回过一份、名下的命令还在跑，主会话又在跑一轮时按停止。它不会再跑了却一直算在飞，会话此后回回停在等子代理。
    @Test func stoppingAfterASubagentReportedEarlySettlesAndTakesTheNextMessage() async throws {
        try await ClaudeTestbed.run(settings: ClaudeTestbed.backgroundSettings) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            let busy = testbed.model.gate()
            testbed.on("BUSY-TURN") { $0.step == 0 ? .call("Bash", ["command": "true", "description": "noop"]) : .held(busy, then: .say("BUSY")) }
            testbed.playEarlyReport()
            try await testbed.bridge.send(SessionMessage(text: ClaudeTestbed.earlyReport), to: id)
            try await testbed.reportedEarly(id)
            try await testbed.bridge.send(SessionMessage(text: "BUSY-TURN"), to: id)
            try await busy.reached()
            try await testbed.bridge.abort(id)
            try testbed.finishNested()
            try await eventually("命令做完就歇下") { testbed.bridge.session(id: id)?.state == .settled }
            try await takesTheNextMessage(testbed, id)
        }
    }

    private func takesTheNextMessage(_ testbed: ClaudeTestbed, _ id: Session.ID) async throws {
        testbed.on("AFTER-STOP", .say("NEXT"))
        try await testbed.bridge.send(SessionMessage(text: "AFTER-STOP"), to: id)
        try await eventually("下一句照常") {
            testbed.bridge.session(id: id)?.state == .settled
                && (try? testbed.transcript(testbed.bridge.session(id: id)?.sessionFile))?.recap.lastReply?.contains("NEXT") == true
        }
    }

    @Test func aStoppedSubagentSettlesTheSessionOnce() async throws {
        try await ClaudeTestbed.run(settings: ClaudeTestbed.backgroundSettings) { testbed in
            try testbed.startConnected()
            let id = try await testbed.runtime.open(in: testbed.work, launchToken: "t", name: nil, model: nil, thinking: nil)
            testbed.playLongSubagent()
            let start = Date()
            _ = try await testbed.bridge.send(SessionMessage(text: ClaudeTestbed.longSubagent), to: id)
            try await eventually("等子代理") { testbed.bridge.session(id: id)?.state == .delegating }
            _ = try await testbed.bridge.send(SessionMessage(text: ClaudeTestbed.stopSubagent), to: id)
            try await testbed.expectSettledOnce(id, since: start, reply: "STOPPED", roster: .interrupted)
        }
    }
}
#endif
