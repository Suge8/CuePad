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
