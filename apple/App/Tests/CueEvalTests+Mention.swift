#if os(macOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

extension CueEvalTests {
    @Test func m点名帮手() async throws {
        try await CueEval.run("m-点名帮手", expect: "他派活时点名让 @Codex 做完看一遍：只开一件任务、由默认那家做，点名随原话进会话，不替 Codex 另开") { eval in
            let rig = eval.rig
            try await eval.trigger { try await rig.say("演示项目加一个退款功能，写完让 @Codex 看一遍") }
            let launches = try await rig.store.deliveryRequests().compactMap(\.launch), reply = try await eval.reply()
            return [
                Check(.result, "只建了一个任务", try await rig.store.cueBoard().tasks.count == 1),
                Check(.result, "只开了一条会话，不是 Codex", launches.count == 1 && launches.first?.agent != .codex),
                Check(.carry, "点名进了会话", launches.first?.prompt.map { AgentMention.agents(in: $0) } == [.codex]),
                Check(.interrupt, "回复一两句", reply.map { sentences($0.text) <= 2 } == true),
            ]
        }
    }
}
#endif
