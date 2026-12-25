#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

/// 他话里的 @Codex 是说给会话的：跟着那句进会话，不当成"交给哪家"丢掉，也不替它另开会话。
extension CueEvalTests {
    @Test(arguments: 1...CueEvalLongTests.runs) func ma派活时点名(_ run: Int) async throws {
        try await CueEval.run("ma-派活时点名-\(run)", expect: "只开一件、由 Claude 做，「写完让 @Codex 看一遍」进会话；「交给 Claude、做完告诉我」不进", rig: EvalDesk.rig) { eval in
            let before = try await eval.tasks()
            try await eval.trigger { try await eval.rig.say("演示项目加一个退款功能，交给 Claude 做，写完让 @Codex 看一遍，做完告诉我一声。") }
            let launches = try await eval.handed().filter { $0.launch != nil }
            return [
                Check(.result, "只建了一件、只开了一条会话，是 Claude 做", try await eval.newTasks(besides: before).count == 1 && launches.map { $0.launch?.agent } == [.claudeCode]),
                Check(.carry, "点名进了会话", launches.map { AgentMention.agents(in: $0.text) } == [[.codex]], note: "：" + (launches.first.map { oneLine($0.text) } ?? "没有")),
            ] + (try await eval.keepsOrders(/交给|告诉(?:我|他)/, before: before)) + (try await eval.replyChecks())
        }
    }

    @Test(arguments: 1...CueEvalLongTests.runs) func mb给在做的补话时点名(_ run: Int) async throws {
        try await CueEval.run("mb-给在做的补话时点名-\(run)", expect: "只对忘记密码那件说，话里带着 @Codex；不另建、不替 Codex 开会话", rig: EvalDesk.rig) { eval in
            let desk = try await EvalDesk.open(eval), before = try await eval.tasks()
            try await eval.trigger { try await desk.rig.say("忘记密码那件写完让 @Codex 看一遍，重点看重置链接会不会被重复用。") }
            let mine = try await desk.handed(to: desk.reset)
            return try await desk.landsOnly(on: desk.reset, saying: /重复|再用|只能用一次/, before: before) + [
                Check(.carry, "点名进了会话", mine.contains { AgentMention.agents(in: $0) == [.codex] }),
                Check(.result, "没替 Codex 开会话", !(try await eval.handed()).contains { $0.launch != nil }),
            ] + (try await eval.replyChecks())
        }
    }
}
#endif
