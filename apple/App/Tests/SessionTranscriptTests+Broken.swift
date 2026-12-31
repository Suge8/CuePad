#if os(macOS)
@testable import CueStore
@testable import CueBridge
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad

/// 库里的对话缺了一截（清理掉了、写库失败过），会话再用起来时从头补全
extension SessionTranscriptTests {
    /// 启动时清理一次，开着 8 天再清理一次
    func keepPrunedFor8Days() async {
        let days = Mutex(0)
        await services.historyStore.keepPruned(timing: Timing(now: { Date.now.addingTimeInterval(Double(days.withLock { $0 }) * 86_400) }) { _ in
            if days.withLock({ $0 += 8; return $0 }) > 8 { throw CancellationError() }
        })
    }

    /// 先读到的一行不是话，送达核对又先写进了新说的那句
    @Test func 一直开着的会话安静7天清理了_又说起来_之前说的也都在() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60)).realPath
        let indexing = indexing(following: AsyncStream { $0.yield([file]) })
        defer { await indexing.stop() }
        try await shows("第一问", "第一答", "第二问", "第二答", in: "s1")
        await keepPrunedFor8Days()
        #expect(try await store.chatMessages(of: "s1").isEmpty)

        let asked = line("u3", "m1", at: .now, user: "第三问")
        try append(
            #"{"type":"model_change","id":"m1","parentId":"a2","timestamp":"\#(Date.now.formatted(Self.iso))","provider":"anthropic","modelId":"claude"}"#, to: file)
        _ = try await eventually(store, { try $0.indexedSession("s1")?.model?.id }, until: { $0 == "claude" })
        try await store.writeDeliveryReceipts(SessionTranscript(sessionID: "s1", messages: [ChatMessage(
            sessionID: "s1", entryID: "u3", seq: 6, role: .user, text: "第三问", at: .now, deliveryID: UUID())], recap: Recap()))
        try append(asked, to: file)
        try await shows("第一问", "第一答", "第二问", "第二答", "第三问", in: "s1")
    }

    /// 别的 Mac 清掉的，删除分两批同步过来，中间已经补全过一次
    @Test func 别的Mac清理了正用着的会话_之前说的也都在() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60)).realPath
        let indexing = indexing(following: AsyncStream { $0.yield([file]) })
        defer { await indexing.stop() }
        try await shows("第一问", "第一答", "第二问", "第二答", in: "s1")
        let removals = try await store.chatMessages(of: "s1").map { RemoteChange.delete(SyncKey(table: .piMessages, id: $0.id.uuidString.lowercased())) }

        #expect(try await store.applyRemote(Array(removals.prefix(2))).isEmpty)
        try append(line("u3", "a2", at: .now, user: "第三问"), to: file)
        try await shows("第一问", "第一答", "第二问", "第二答", "第三问", in: "s1")

        #expect(try await store.applyRemote(Array(removals.suffix(2))).isEmpty)
        try append(line("a3", "u3", at: .now, reply: "第三答"), to: file)
        try await shows("第一问", "第一答", "第二问", "第二答", "第三问", "第三答", in: "s1")
    }

    /// Pi 打开旧格式的会话时截短原文件、逐行写回，写完才连上 CuePad：手机这会儿点开，读到的只有前半段
    @Test func 手机点开时会话文件正写到一半_写完接着用_整段都在() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-10 * 86_400)).realPath
        let (live, files) = AsyncStream<Set<URL>>.makeStream()
        let indexing = indexing(following: live)
        defer { await indexing.stop() }
        _ = try await eventually(store, { try $0.indexedSession("s1") }, until: { $0 != nil })
        try await services.executor.start()

        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        try FileHandle(forWritingTo: file).truncate(atOffset: 0)
        try append(lines.prefix(3).joined(separator: "\n"), to: file)
        #expect(try await openOnPhone("s1")?.status == .known(.succeeded))
        #expect(try await store.chatMessages(of: "s1").map(\.text) == ["第一问", "第一答"])

        try append(lines.dropFirst(3).joined(separator: "\n"), to: file)
        files.yield([file])
        try await shows("第一问", "第一答", "第二问", "第二答", in: "s1")
    }

    /// 托管过的两条是 `pi --session <路径>` 开的，文件名里没有编号；`moved` 那条路径后来给了终端里新开的 `other`
    @Test func 断开那家之前排上的从头读_只补托管过的_别的一句也不进库() async throws {
        let at = Date.now.addingTimeInterval(-10 * 86_400), theirs = try sessionFile("theirs", at: at).realPath
        let folder = theirs.deletingLastPathComponent(), mine = folder.appending(path: "research.jsonl"), moved = folder.appending(path: "notes.jsonl")
        for (id, file) in [("mine", mine), ("moved", moved)] {
            try FileManager.default.moveItem(at: try sessionFile(id, at: at), to: file)
            try await services.stateRecorder.update(sessionID: id, state: .settled, launchToken: "launch-\(id)", hosted: true, agent: .pi)
            try await services.stateRecorder.end(sessionID: id)
        }
        await backfill()
        #expect(try await Set(store.indexedSessions().map(\.id)) == ["mine", "moved", "theirs"])

        try FileManager.default.removeItem(at: moved)
        try FileManager.default.moveItem(at: try sessionFile("other", at: .now), to: moved)
        for (id, file) in [("mine", mine), ("moved", moved), ("theirs", theirs)] { services.indexers[.pi]!.restore(id, in: file) }
        try await services.historyStore.forget(.pi)
        await backfill(scope: try await services.historyStore.hostedScope(of: .pi))
        #expect(try await store.chatMessages(of: "mine").map(\.text) == ["第一问", "第一答", "第二问", "第二答"])
        #expect(try await Set(store.indexedSessions().map(\.id)) == ["mine", "moved"])
        for id in ["moved", "theirs", "other"] { #expect(try await store.chatMessages(of: id).isEmpty) }
    }

    @Test func 会话文件没了_手机点开当场说找不到() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-10 * 86_400)).realPath
        let indexing = indexing(following: AsyncStream { _ in })
        defer { await indexing.stop() }
        _ = try await eventually(store, { try $0.indexedSession("s1") }, until: { $0 != nil })
        try await services.executor.start()
        try FileManager.default.removeItem(at: file)
        #expect(try await openOnPhone("s1")?.status == .known(.failed))
    }

    @Test func 写库失败过的会话_能写了再有新内容_漏掉的也补上() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60)).realPath
        let indexing = indexing(following: AsyncStream { $0.yield([file]) })
        defer { await indexing.stop() }
        try await shows("第一问", "第一答", "第二问", "第二答", in: "s1")
        let raw = RawDB(services.location.databaseURL)
        try raw.exec("CREATE TRIGGER full BEFORE INSERT ON piMessages BEGIN SELECT RAISE(ABORT, '磁盘满了'); END;")
        try append(line("u3", "a2", at: .now, user: "第三问"), to: file)
        try await eventually("报了没记下") { services.startupIssues.count == 1 }
        try append(line("a3", "u3", at: .now, reply: "第三答"), to: file)
        await quietPeriod(.milliseconds(300))
        #expect(services.startupIssues.count == 1, "同一个会话没补上之前只报一次")

        try raw.exec("DROP TRIGGER full;")
        try append(line("u4", "a3", at: .now, user: "第四问"), to: file)
        try await shows("第一问", "第一答", "第二问", "第二答", "第三问", "第三答", "第四问", in: "s1")
    }

    @Test func 写库失败过的会话_没再说新的_手机点开也补上() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60)).realPath
        let indexing = indexing(following: AsyncStream { $0.yield([file]) })
        defer { await indexing.stop() }
        try await shows("第一问", "第一答", "第二问", "第二答", in: "s1")
        try await services.executor.start()
        let raw = RawDB(services.location.databaseURL)
        try raw.exec("CREATE TRIGGER full BEFORE INSERT ON piMessages BEGIN SELECT RAISE(ABORT, '磁盘满了'); END;")
        try append(line("u3", "a2", at: .now, user: "第三问"), line("a3", "u3", at: .now, reply: "第三答"), to: file)
        try await eventually("报了没记下") { services.startupIssues.count == 1 }
        try raw.exec("DROP TRIGGER full;")
        #expect(try await openOnPhone("s1")?.status == .known(.succeeded))
        #expect(try await store.chatMessages(of: "s1").map(\.text) == ["第一问", "第一答", "第二问", "第二答", "第三问", "第三答"])
    }
}
#endif
