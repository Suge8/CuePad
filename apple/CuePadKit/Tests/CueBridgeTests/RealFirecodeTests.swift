#if os(macOS)
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

@MainActor
@Suite(RealAgents.needs(.pi), RealAgents.tiered)
struct RealFirecodeTests {
    private func script(_ pi: PiProcess, _ prompt: String, _ action: String, worker: String) -> FakeGate {
        let arguments: [String: any Sendable] = action == "kill"
            ? ["action": "kill", "worker": worker] : ["action": "start", "worker": worker, "role": "工程师", "prompt": "子任务"]
        pi.model.on(prompt, .call("subagents", arguments), .say("TOOL_DONE"))
        let gate = pi.model.gate()
        pi.model.on({ $0.prompt == "子任务" }) { _ in .held(gate, then: .say("子任务做完")) }
        return gate
    }

    @Test func subagentsAreSummarizedOnTheMasterSessionAndTheirEventsAreNotYourPrompt() async throws {
        let pi = try await PiProcess(extraExtensions: [], firecode: true)
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        let log = ChangeLog(bridge)
        try await eventually("桥发现指挥官会话") { !bridge.sessions.isEmpty }

        let gate = script(pi, "派个子代理", "start", worker: "ui")
        try pi.prompt("派个子代理")
        try await eventually("子代理出现在指挥官会话的摘要里、选定了模型（或 subagents 工具报错）") {
            bridge.sessions.first?.subagents.first.map { $0.name == "ui" && $0.model != nil } == true || pi.subagentsToolFailed
        }
        try pi.requireSubagentsTool()
        let ui = try #require(bridge.sessions.first?.subagents.first)
        #expect(ui.role == "工程师" && ui.startedAt != nil && bridge.sessions.first?.availableModels.contains { $0.name == ui.model } == true)

        try await eventually("指挥官歇下、等子代理") {
            recap(of: bridge.sessions.first)?.lastReply == "TOOL_DONE" && bridge.sessions.first?.state == .delegating
        }
        let start = try #require(bridge.sessions.first?.busySince)
        let dispatched = try #require(recap(of: bridge.sessions.first)?.answeredAt)

        try await bridge.abort(try #require(bridge.sessions.first?.id))
        #expect(bridge.sessions.first?.state == .delegating)
        gate.openForever()

        try await eventually("指挥官回应了子代理事件") {
            recap(of: bridge.sessions.first)?.lastReply?.contains("firecode_master_event") == true
        }
        #expect(recap(of: bridge.sessions.first)?.lastPrompt == "派个子代理")
        try await eventually("全部歇下") { bridge.sessions.first?.state == .settled }
        let turn = try #require(bridge.sessions.first?.turnStartedAt)
        let answered = try #require(recap(of: bridge.sessions.first)?.answeredAt)
        #expect(dispatched < turn && turn <= answered, "\(dispatched) \(turn) \(answered)")
        #expect(bridge.sessions.first?.busySince == nil)
        let done = try #require(bridge.sessions.first?.subagents.first)
        #expect(done.phase == .known(.done) && !done.action.isEmpty)
        #expect(try #require(done.settledAt) >= #require(done.startedAt))
        #expect(try #require(done.progressAt) > #require(ui.progressAt))
        let busy = log.changes.compactMap { change -> Date? in
            guard case .stateChanged(let session, _) = change else { return nil }
            return session.busySince
        }
        #expect(busy.allSatisfy { $0 == start }, "从派活到全部歇下只有一段连续处理")
        #expect(bridge.sessions.count == 1)
        try await eventually("日志记下了") { log.changes.filter { if case .appeared = $0 { true } else { false } }.count == 1 }
    }

    @Test func aReviewOfTheDeliveredWorkKeepsTheSessionWorkingUntilItSettles() async throws {
        let pi = try await PiProcess(extraExtensions: [], firecode: true)
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        try await eventually("桥发现会话") { !bridge.sessions.isEmpty }
        let gate = pi.model.gate()
        pi.model.on({ _ in true }) { _ in .held(gate, then: .say("没有结论")) }

        try pi.prompt("/fire-review")
        try await eventually("审查者在审（停在假模型里）：这一轮歇了，会话仍算工作中") { bridge.sessions.first?.state == .reviewing }

        gate.openForever()
        try await eventually("审查落定才歇下") { bridge.sessions.first?.state == .settled }
    }

    @Test func aHostedMasterOutlivesAKilledSubagentWhileAnotherIsStillRunning() async throws {
        let idleSeconds = 1
        let pi = try await PiProcess(extraExtensions: [], firecode: true, env: ["CUEPAD_HOSTED": "\(idleSeconds)"])
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        var gate = script(pi, "派 a", "start", worker: "a")
        try pi.prompt("派 a")
        try await eventually("桥发现指挥官会话") { !bridge.sessions.isEmpty }
        let id = bridge.sessions[0].id
        func delegating(after prompt: String) -> Bool {
            let session = bridge.session(id: id)
            return session?.state == .delegating && recap(of: session)?.lastPrompt == prompt
        }
        try await eventually("子代理 a 在跑（停在假模型里）") { delegating(after: "派 a") }
        gate = script(pi, "派 b", "start", worker: "b")
        try pi.prompt("派 b")
        try await eventually("子代理 b 在跑（停在假模型里）") { delegating(after: "派 b") }
        try pi.requireSubagentsTool()
        _ = script(pi, "移除 a", "kill", worker: "a")
        try pi.prompt("移除 a")
        try await eventually("a 被移除，b 还在跑") { delegating(after: "移除 a") && bridge.session(id: id)?.subagents.map(\.name) == ["b"] }

        await quietPeriod(.seconds(idleSeconds * 3))
        try #require(bridge.session(id: id)?.state == .delegating, "b 还在跑，托管进程不该到点退出")

        gate.openForever()
        try await eventually("全部做完后到点退出") { bridge.session(id: id) == nil }
    }
}
#endif
