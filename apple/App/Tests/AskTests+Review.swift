#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 复核 feat/ask：越权、并发、副作用与读回。用 AskTests 的那套（真命令行、假扩展、每条会话一个 Agent 进程）。
extension AskTests {
    /// 同一轮里同时起两个 cuepad ask（问两条不同的会话）：BEGIN IMMEDIATE 下只成一条
    @Test func 审_同一轮并发起两个ask_只成一条() async throws {
        let sessions = try await hosted("asker", "one", "two")
        try await userTalks("两边都问问", to: "asker")
        let first = try agentRuns("ask", "one", "你那边？", in: "asker")
        let second = try agentRuns("ask", "two", "你那边？", in: "asker")
        let (a, b) = (try await first.result(), try await second.result())
        #expect([a.code, b.code].sorted() == [0, 1], "\(a) \(b)")
        try await Task.sleep(for: .seconds(1))
        #expect((sessions["one"]?.messages.count ?? 0) + (sessions["two"]?.messages.count ?? 0) <= 1)
    }

    /// 出错停下的会话有东西等他看（`needsYou`），不是空闲：同伴的一轮开在它上面，出错就被盖掉
    @Test func 审_对方出错停下时不问() async throws {
        let sessions = try await hosted("asker", "target")
        let target = try #require(sessions["target"])
        try await userTalks("跑个构建", to: "target")
        target.setState(["kind": "error", "error": "构建挂了：磁盘满"])
        try await eventually("对方出错停下") { try await services.store.sessionState("target")?.state == .known(.error) }
        try await userTalks("问问 target", to: "asker")
        let asking = try await agentRuns("ask", "target", "你那边怎么样？", in: "asker").result()
        #expect(asking.code != 0, "出错停下的会话照样被问：\(asking)")
        if asking.code == 0 {
            try await eventually("对方收到") { target.messages.count == 2 }
            try answers("还行", in: "target")
            let after = try await eventually(services.store, { try $0.sessionState("target") }) { $0?.answered == true }
            #expect(after?.state == .known(.error), "问完之后出错不见了：\(String(describing: after?.state))")
        }
    }
}
#endif
