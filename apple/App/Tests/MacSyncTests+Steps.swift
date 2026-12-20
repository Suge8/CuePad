#if os(macOS)
import CloudKit
import CueStore
@testable import CueSync
import CueTestSupport
import Foundation
import Testing
@testable import CuePad
@testable import CueBridge

extension MacSyncTests {
    @Test func 手机点开在跑的一轮里的一步_同一个文件读两次_这一轮结束又开下一轮_每一步都是它自己的详情() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, host: "phone")
        let file = mac.directory.appending(path: "sessions/--work--/s.jsonl")
        let log = SessionFile(url: file, sessionID: "s", cwd: mac.directory.path)
        try log.reset()
        _ = try await StateRecorder(store: mac.services.store, hostID: TestApp.hostID).update(sessionID: "s", state: .tool, agent: .pi)
        var checkpoint: HistoryCheckpoint?
        func macReads() async throws {
            let update = try History.index(file: file, agent: .pi, from: checkpoint, files: mac.services.store.files)
            checkpoint = update.checkpoint
            await mac.services.consumeHistory(AsyncStream { $0.yield(.updated(update)); $0.finish() }, agent: .pi)
        }
        for side in [mac, phone] { side.services.startSync() }
        try await mac.services.executor.start()
        let pulling = Task {
            while !Task.isCancelled {
                await mac.services.syncing.syncNow()
                await phone.services.syncing.syncNow()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { await pulling.stop() }

        func running(_ what: String, _ ready: @escaping @Sendable (ChatMessage.Tools) -> Bool) async throws -> (SessionState, ChatMessage.Tools) {
            let session = try #require(try await eventually(phone.services.store, { try $0.sessionState("s") }) {
                $0?.pendingTools.map(ready) ?? false
            }, "手机上：\(what)")
            return (session, try #require(session.pendingTools))
        }
        func open(_ index: Int, in what: String, _ ready: @escaping @Sendable (ChatMessage.Tools) -> Bool) async throws -> ToolCallDetail {
            let (session, tools) = try await running(what, ready)
            let calls = try #require(tools.items[index].calls)
            try await phone.services.fetchStep(index, calls: calls, of: nil, in: session)
            let (_, filled) = try await running("\(what)：第 \(index) 步的详情同步回来") { $0.items[index].calls == calls && $0.items[index].detail != nil }
            return try #require(filled.items[index].detail)
        }

        try log.user("看一下 queue.swift，再跑一遍测试")
        try log.tool("read", id: "r1", arguments: ["path": "queue.swift"], output: "第一次读到的 queue.swift")
        try log.tool("bash", id: "b1", arguments: ["command": "swift test"], output: "12 个用例全过")
        try await macReads()
        _ = try #require(try await eventually(mac.services.store, { try $0.sessionState("s") }) {
            $0?.pendingTools?.items.count == 2
        }, "Mac 上：第一轮的经过")
        let read = try await open(0, in: "第一轮在跑、读了一次") { $0.items.count == 2 }
        #expect(read.output == "第一次读到的 queue.swift")
        let ran = try await open(1, in: "第一轮在跑") { $0.items.count == 2 }
        #expect(ran.command == "swift test" && ran.output == "12 个用例全过")

        try log.tool("read", id: "r2", arguments: ["path": "queue.swift"], output: "第二次读到的 queue.swift")
        try await macReads()
        let (_, merged) = try await running("第二次读并进第一步") { $0.items.first?.calls == ["r1", "r2"] }
        #expect(merged.items[0].detail == nil, "并进来的一步不再带着只读了一次时的详情")
        #expect(merged.items[1].detail == ran)
        let both = try await open(0, in: "读了两次") { $0.items.first?.calls == ["r1", "r2"] }
        #expect(both.output == "第一次读到的 queue.swift\n第二次读到的 queue.swift")

        try log.reply("测试全过")
        try await macReads()
        let answer = try #require(try await eventually(phone.services.store, { try $0.chatMessages(of: "s").last { $0.role == .known(.pi) } }) {
            $0?.text == "测试全过"
        }, "手机上：第一轮的回答落下")
        #expect(answer.tools?.items.map(\.detail) == [both, ran], "这一轮结束时详情带到了那条回答上")

        try log.user("再跑一遍")
        try log.tool("bash", id: "b2", arguments: ["command": "swift test --parallel"], output: "并行跑也全过")
        try await macReads()
        let (_, next) = try await running("第二轮在跑") { $0.items.first?.calls == ["b2"] }
        #expect(next.items[0].detail == nil, "同一位置的新一步不带上一轮的详情")
        let again = try await open(0, in: "第二轮在跑") { $0.items.first?.calls == ["b2"] }
        #expect(again.command == "swift test --parallel" && again.output == "并行跑也全过")
        let kept = try await phone.services.store.chatMessages(of: "s").last { $0.role == .known(.pi) }
        #expect(kept?.tools?.items.map(\.detail) == [both, ran], "上一轮的回答照旧是它自己的详情")
    }
}
#endif
