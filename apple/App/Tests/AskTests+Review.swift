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
}
#endif
