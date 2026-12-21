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

/// 一台 Mac 读着会话 "s" 的文件，一台手机，共用一朵模拟云；两边一直在拉
@MainActor private final class StepRig {
    let cloud: SimulatedCloud
    let mac: TestApp
    let phone: TestApp
    let log: SessionFile
    let macReads: MacReading
    private var pulling: Task<Void, Never>?

    init() async throws {
        let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
        self.cloud = cloud
        mac = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        phone = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, host: "phone")
        let file = mac.directory.appending(path: "sessions/--work--/s.jsonl")
        log = SessionFile(url: file, sessionID: "s", cwd: mac.directory.path)
        try log.reset()
        _ = try await StateRecorder(store: mac.services.store, hostID: TestApp.hostID).update(sessionID: "s", state: .tool, agent: .pi)
        macReads = MacReading(mac, file: file)
        for side in [mac, phone] { side.services.startSync() }
        try await mac.services.executor.start()
        let (mac, phone) = (mac, phone)
        pulling = Task {
            while !Task.isCancelled {
                await mac.services.syncing.syncNow()
                await phone.services.syncing.syncNow()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    func stop() async { await pulling?.stop() }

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

    func answer(_ ready: @escaping @Sendable (ChatMessage) -> Bool) async throws -> ChatMessage {
        try #require(try await eventually(phone.services.store, { try $0.chatMessages(of: "s").last { $0.role == .known(.pi) } }) {
            $0.map(ready) ?? false
        }, "手机上：回答落下")
    }

    func cloudRecord(_ id: UUID) async throws -> CKRecord {
        try #require(try await cloud.records([CKRecord.ID(recordName: id.uuidString.lowercased(), zoneID: CloudSync.zoneID)]).first)
    }
}

extension ChatMessage.Tools {
    /// 照库里存详情的写法（`JSONColumn`）量
    fileprivate var detailBytes: Int {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        return items.compactMap(\.detail).map { (try? encoder.encode($0).count) ?? 0 }.reduce(0, +)
    }
    fileprivate var opened: [Int] { items.indices.filter { items[$0].detail != nil } }
}

extension MacSyncTests {
    @Test func 手机点开在跑的一轮里的一步_同一个文件读两次_这一轮结束又开下一轮_每一步都是它自己的详情() async throws {
        let rig = try await StepRig()
        defer { await rig.stop() }
        let (log, macReads) = (rig.log, rig.macReads)

        try log.user("看一下 queue.swift，再跑一遍测试")
        try log.tool("read", id: "r1", arguments: ["path": "queue.swift"], output: "第一次读到的 queue.swift")
        try log.tool("bash", id: "b1", arguments: ["command": "swift test"], output: "12 个用例全过")
        try await macReads.read()
        let ran = try #require(try await rig.open(1, in: "第一轮在跑") { $0.items.count == 2 }.detail)
        #expect(ran.command == "swift test" && ran.output == "12 个用例全过")

        rig.mac.host.beforeStepDetail = [{
            try log.tool("read", id: "r2", arguments: ["path": "queue.swift"], output: "第二次读到的 queue.swift")
            try await macReads.read()
        }]
        let read = try await rig.open(0, in: "点开时只读了一次，Mac 取详情时又读了一次") { $0.items.count == 2 && $0.items[0].calls == ["r1"] }
        #expect(read.calls == ["r1", "r2"], "写回前发现并进了一次调用，按这一步当下的调用重取")
        #expect(read.detail?.output == "第一次读到的 queue.swift\n第二次读到的 queue.swift")

        try log.tool("read", id: "r3", arguments: ["path": "queue.swift"], output: "第三次读到的 queue.swift")
        try await macReads.read()
        let (_, merged) = try await rig.running("第三次读并进第一步") { $0.items.first?.calls == ["r1", "r2", "r3"] }
        #expect(merged.items[0].detail == nil, "并进来的一步不再带着读两次时的详情")
        #expect(merged.items[1].detail == ran)
        let all = try #require(try await rig.open(0, in: "读了三次") { $0.items.first?.calls == ["r1", "r2", "r3"] }.detail)
        #expect(all.output == "第一次读到的 queue.swift\n第二次读到的 queue.swift\n第三次读到的 queue.swift")

        try log.reply("测试全过")
        try await macReads.read()
        let answer = try await rig.answer { $0.text == "测试全过" }
        #expect(answer.tools?.items.map(\.detail) == [all, ran], "这一轮结束时详情带到了那条回答上")

        try log.user("再跑一遍")
        try log.tool("bash", id: "b2", arguments: ["command": "swift test --parallel"], output: "并行跑也全过")
        try await macReads.read()
        let (_, next) = try await rig.running("第二轮在跑") { $0.items.first?.calls == ["b2"] }
        #expect(next.items[0].detail == nil, "同一位置的新一步不带上一轮的详情")
        let again = try #require(try await rig.open(0, in: "第二轮在跑") { $0.items.first?.calls == ["b2"] }.detail)
        #expect(again.command == "swift test --parallel" && again.output == "并行跑也全过")
        let kept = try await rig.phone.services.store.chatMessages(of: "s").last { $0.role == .known(.pi) }
        #expect(kept?.tools?.items.map(\.detail) == [all, ran], "上一轮的回答照旧是它自己的详情")
    }

    @Test func 手机连着点开很多大输出的步_记录带的详情不超过预算_最近点开的还在_被丢的再点能重取到() async throws {
        let rig = try await StepRig()
        defer { await rig.stop() }
        let steps = 14
        func output(_ step: Int) -> String {
            (0..<40).map { "第 \(step) 份日志第 \($0) 行：" + String(repeating: "这一行是很长的中文输出", count: 20) }.joined(separator: "\n")
        }
        try rig.log.user("把这些日志都打出来")
        for step in 0..<steps { try rig.log.tool("bash", id: "b\(step)", arguments: ["command": "cat log-\(step).txt"], output: output(step)) }
        try await rig.macReads.read()
        for step in 0..<steps { _ = try await rig.open(step, in: "点开第 \(step) 步") { $0.items.count == steps } }

        let (_, tools) = try await rig.running("点完了") { $0.items[steps - 1].detail != nil }
        let kept = tools.opened
        #expect(tools.detailBytes <= ChatMessage.Tools.detailBudget, "带着的详情 \(tools.detailBytes) 字节")
        #expect(kept == Array((steps - kept.count)..<steps), "留下的是最近点开的那几步：\(kept)")
        #expect(kept.count >= 8 && kept.count < steps, "丢了最早点开的几步，这样满的输出放得下 8 份以上：留下 \(kept.count) 份")
        let record = try await rig.cloudRecord(SessionState.recordID(sessionID: "s"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let uploaded = try decoder.decode(ChatMessage.Tools.self, from: Data(try #require(record.encryptedValues["pendingTools"] as String?).utf8))
        #expect(uploaded.opened == kept && uploaded.detailBytes <= ChatMessage.Tools.detailBudget, "云上那条会话记录带的就是这些")

        let first = try #require(try await rig.open(0, in: "再点最早被丢的那一步") { $0.items[0].detail == nil }.detail)
        #expect(first.output.contains("第 0 份日志"))
        let (_, refilled) = try await rig.running("重取的那一步同步回来") { $0.items[0].detail != nil }
        #expect(refilled.detailBytes <= ChatMessage.Tools.detailBudget)
        #expect(refilled.items[steps - 1].detail != nil && refilled.items[kept[0]].detail == nil, "这次丢的是剩下里最早点开的那一步")

        try rig.log.reply("都打出来了")
        try await rig.macReads.read()
        let answer = try await rig.answer { $0.text == "都打出来了" }
        let answered = try #require(answer.tools)
        #expect(answered.opened == refilled.opened, "这一轮落成回答时带着在跑时留下的详情")
        let gone = try #require(answered.items.indices.first { answered.items[$0].detail == nil })
        try await rig.phone.services.fetchStep(gone, calls: try #require(answered.items[gone].calls), of: answer.id, in: try #require(try await rig.phone.services.store.sessionState("s")))
        let reopened = try #require(try await rig.answer { $0.tools?.items[gone].detail != nil }.tools)
        #expect(reopened.detailBytes <= ChatMessage.Tools.detailBudget, "回答上点开的同样受预算管")
        #expect(reopened.items[steps - 1].detail != nil)
    }
}
#endif
