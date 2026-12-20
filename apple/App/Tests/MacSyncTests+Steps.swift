#if os(macOS)
import CloudKit
import CueStore
@testable import CueSync
import CueTestSupport
import Foundation
import Testing
@testable import CuePad
@testable import CueBridge

@MainActor private final class MacReading {
    let app: TestApp
    let file: URL
    private var checkpoint: HistoryCheckpoint?

    init(_ app: TestApp, file: URL) {
        self.app = app
        self.file = file
    }

    func read() async throws {
        let update = try History.index(file: file, agent: .pi, from: checkpoint, files: app.services.store.files)
        checkpoint = update.checkpoint
        await app.services.consumeHistory(AsyncStream { $0.yield(.updated(update)); $0.finish() }, agent: .pi)
    }
}

extension MacSyncTests {
    @Test func 手机点开在跑的一轮里的一步_同一个文件读两次_这一轮结束又开下一轮_每一步都是它自己的详情() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        let mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, host: "phone")
        let file = mac.directory.appending(path: "sessions/--work--/s.jsonl")
        let log = SessionFile(url: file, sessionID: "s", cwd: mac.directory.path)
        try log.reset()
        _ = try await StateRecorder(store: mac.services.store, hostID: TestApp.hostID).update(sessionID: "s", state: .tool, agent: .pi)
        let macReads = MacReading(mac, file: file)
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
        func open(_ index: Int, in what: String, _ ready: @escaping @Sendable (ChatMessage.Tools) -> Bool) async throws -> ChatMessage.Tools.Item {
            let (session, tools) = try await running(what, ready)
            let first = try #require(tools.items[index].calls?.first)
            try await phone.services.fetchStep(index, calls: try #require(tools.items[index].calls), of: nil, in: session)
            let (_, filled) = try await running("\(what)：第 \(index) 步的详情同步回来") { $0.items[index].calls?.first == first && $0.items[index].detail != nil }
            return filled.items[index]
        }

        try log.user("看一下 queue.swift，再跑一遍测试")
        try log.tool("read", id: "r1", arguments: ["path": "queue.swift"], output: "第一次读到的 queue.swift")
        try log.tool("bash", id: "b1", arguments: ["command": "swift test"], output: "12 个用例全过")
        try await macReads.read()
        let ran = try #require(try await open(1, in: "第一轮在跑") { $0.items.count == 2 }.detail)
        #expect(ran.command == "swift test" && ran.output == "12 个用例全过")

        mac.host.beforeStepDetail = [{
            try log.tool("read", id: "r2", arguments: ["path": "queue.swift"], output: "第二次读到的 queue.swift")
            try await macReads.read()
        }]
        let read = try await open(0, in: "点开时只读了一次，Mac 取详情时又读了一次") { $0.items.count == 2 && $0.items[0].calls == ["r1"] }
        #expect(read.calls == ["r1", "r2"], "写回前发现并进了一次调用，按这一步当下的调用重取")
        #expect(read.detail?.output == "第一次读到的 queue.swift\n第二次读到的 queue.swift")

        try log.tool("read", id: "r3", arguments: ["path": "queue.swift"], output: "第三次读到的 queue.swift")
        try await macReads.read()
        let (_, merged) = try await running("第三次读并进第一步") { $0.items.first?.calls == ["r1", "r2", "r3"] }
        #expect(merged.items[0].detail == nil, "并进来的一步不再带着读两次时的详情")
        #expect(merged.items[1].detail == ran)
        let all = try #require(try await open(0, in: "读了三次") { $0.items.first?.calls == ["r1", "r2", "r3"] }.detail)
        #expect(all.output == "第一次读到的 queue.swift\n第二次读到的 queue.swift\n第三次读到的 queue.swift")

        try log.reply("测试全过")
        try await macReads.read()
        let answer = try #require(try await eventually(phone.services.store, { try $0.chatMessages(of: "s").last { $0.role == .known(.pi) } }) {
            $0?.text == "测试全过"
        }, "手机上：第一轮的回答落下")
        #expect(answer.tools?.items.map(\.detail) == [all, ran], "这一轮结束时详情带到了那条回答上")

        try log.user("再跑一遍")
        try log.tool("bash", id: "b2", arguments: ["command": "swift test --parallel"], output: "并行跑也全过")
        try await macReads.read()
        let (_, next) = try await running("第二轮在跑") { $0.items.first?.calls == ["b2"] }
        #expect(next.items[0].detail == nil, "同一位置的新一步不带上一轮的详情")
        let again = try #require(try await open(0, in: "第二轮在跑") { $0.items.first?.calls == ["b2"] }.detail)
        #expect(again.command == "swift test --parallel" && again.output == "并行跑也全过")
        let kept = try await phone.services.store.chatMessages(of: "s").last { $0.role == .known(.pi) }
        #expect(kept?.tools?.items.map(\.detail) == [all, ran], "上一轮的回答照旧是它自己的详情")
    }
}
#endif
