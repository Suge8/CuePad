#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
@testable import CueBridge

extension ClaudeTestbed {
    static let backgroundWork = "BACKGROUND-WORK now"
    static let earlyReport = "EARLY-REPORT now"
    static let longSubagent = "LONG-SUBAGENT now"
    static let stopSubagent = "Stop the background subagent now with the TaskStop tool"

    func playBackgroundWork() {
        let background = gated(on: backgroundRelease, then: "BG_DONE")
        on("BACKGROUND-WORK") { request in
            switch request.step {
            case 0: launch("ticker", task: "SUBTASK-TICKER")
            case 1: .call("Bash", ["command": background, "run_in_background": true, "description": "bg"])
            default: .say("launched")
            }
        }
        on("SUBTASK-TICKER") { $0.step == 0 ? .call("Bash", ["command": "echo SUB_DONE", "description": "sub"]) : report("SUB_DONE", in: $0) }
        on("<task-notification>") { .say($0.prompt.contains("Background command") ? "BG_DONE" : "SUB_DONE") }
    }

    func finishBackgroundWork(_ id: Session.ID) async throws {
        try await eventually("交回子代理的那一轮做完，只等后台命令") {
            guard let session = bridge.session(id: id), session.state == .delegating else { return false }
            return (try? transcript(session.sessionFile))?.recap.lastReply?.contains("SUB_DONE") == true
        }
        try Data().write(to: backgroundRelease)
    }

    private var backgroundRelease: URL { root.appending(path: "background-release") }
    private var nestedRelease: URL { root.appending(path: "nested-release") }

    func finishEarlyReport(_ id: Session.ID) async throws {
        try await reportedEarly(id)
        try finishNested()
    }

    func reportedEarly(_ id: Session.ID) async throws {
        try await eventually("子代理交回 WAITING，只等它的后台命令") {
            guard let session = bridge.session(id: id), session.state == .delegating else { return false }
            return (try? transcript(session.sessionFile))?.recap.lastReply?.contains("WAITING") == true
        }
    }

    func finishNested() throws { try Data().write(to: nestedRelease) }

    /// 子代理先交回 WAITING，名下的后台命令做完时它被叫醒再跑一次、再报 NESTED_DONE。叫醒它的通知和工具结果同在你的一条话里。
    /// auto 模式下子代理经 SubagentHandback 交报告，它只收一份：叫醒后的这一份走 SendMessage（`to: main`；按需加载的工具，先 ToolSearch 取来）。
    /// 别的模式没有 SubagentHandback（2.1.332），报告就是子代理最后说的话。假模型是不转 auto 安全检查的网关，托管会话头一回被拒就换成逐条问，走的是后者。
    /// 子代理的报告以 `<agent-message>` 作为你的话进主线程。
    func playEarlyReport() {
        let nested = gated(on: nestedRelease, then: "NESTED")
        on("EARLY-REPORT") { $0.step == 0 ? launch("nested", task: "SUBTASK-NESTED") : .say("launched") }
        // 叫醒后的工具结果与 "Tool loaded." 同在一条：最近一句话不再是交给它的任务，按整段对话认这个子代理
        let subagent: @Sendable (FakeRequest) -> FakeReply = { request in
            let last = request.lastUserMessage
            if last.contains(#""tool_reference""#) { return .call("SendMessage", ["to": "main", "summary": "nested done", "message": "NESTED_DONE"]) }
            let woken = #"Background command \"nested\""#
            if last.contains("<task-notification>") && last.contains(woken) {
                return .call("ToolSearch", ["query": "select:SendMessage", "max_results": 1])
            }
            if !request.tools.contains("SubagentHandback") && String(decoding: request.body, as: UTF8.self).contains(woken) { return .say("NESTED_DONE") }
            return switch request.step {
            case 0: .call("Bash", ["command": nested, "run_in_background": true, "description": "nested"])
            case 1: report("WAITING", in: request)
            default: .say("waiting")
            }
        }
        model.on({ $0.isSubagent("SUBTASK-NESTED") }, reply: subagent)
        let report: @Sendable (FakeRequest) -> FakeReply = { request in
            request.isSubagent("SUBTASK-NESTED") ? subagent(request)
                : .say(String(decoding: request.body, as: UTF8.self).contains("NESTED_DONE") ? "NESTED_DONE" : "WAITING")
        }
        on("<agent-message", reply: report)
        on("<task-notification>", reply: report)
    }

    func playLongSubagent() {
        let victim = #"python3 -c "import time; time.sleep(60)"; echo V"#
        on("LONG-SUBAGENT") { $0.step == 0 ? launch("victim", task: "SUBTASK-VICTIM") : .say("launched") }
        on("SUBTASK-VICTIM") { $0.step == 0 ? .call("Bash", ["command": victim, "description": "victim"]) : report("V", in: $0) }
        on("TaskStop") { request in
            guard request.step == 0 else { return .say("STOPPED") }
            let agent = String(decoding: request.body, as: UTF8.self).firstMatch(of: /agentId: (\w+)/)?.1
            return .call("TaskStop", ["task_id": agent.map(String.init) ?? ""])
        }
        on("<task-notification>") { _ in .say("STOPPED") }
    }
}

private func gated(on marker: URL, then echo: String) -> String { #"while [ ! -e '\#(marker.path)' ]; do sleep 0.05; done; echo \#(echo)"# }

private func launch(_ description: String, task: String) -> FakeReply {
    .call("Agent", ["subagent_type": "general-purpose", "run_in_background": true, "description": description, "prompt": task])
}

private func handback(_ message: String) -> FakeReply { .call("SubagentHandback", ["message": message]) }

private func report(_ message: String, in request: FakeRequest) -> FakeReply {
    request.tools.contains("SubagentHandback") ? handback(message) : .say(message)
}

private extension FakeRequest {
    /// 交给子代理的任务是它那段对话的头一句话
    func isSubagent(_ task: String) -> Bool { messages.first { $0.role == .user }?.text.contains(task) == true }

    var lastUserMessage: String {
        let last = (json["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "user" }
        return last.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
#endif
