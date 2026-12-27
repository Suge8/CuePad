#if os(macOS)
@testable import CueStore
@testable import CueBridge
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SessionTranscriptTests {
    let rig = TestApp()
    var services: AppServices { rig.services }
    var store: CueStore { services.store }

    static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    func line(_ id: String, _ parent: String?, at: Date, user text: String) -> String {
        #"{"type":"message","id":"\#(id)","parentId":\#(parent.map { "\"\($0)\"" } ?? "null"),"timestamp":"\#(at.formatted(Self.iso))","message":{"role":"user","content":"\#(text)","timestamp":1}}"#
    }

    func line(_ id: String, _ parent: String, at: Date, reply text: String) -> String {
        #"{"type":"message","id":"\#(id)","parentId":"\#(parent)","timestamp":"\#(at.formatted(Self.iso))","message":{"role":"assistant","stopReason":"stop","content":[{"type":"text","text":"\#(text)"}],"timestamp":2}}"#
    }

    func sessionFile(_ sessionID: String, at: Date) throws -> URL {
        let directory = rig.piPaths.sessionsDirectory.appending(path: "--work-x--")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(sessionID).jsonl")
        let lines = [
            #"{"type":"session","version":3,"id":"\#(sessionID)","timestamp":"\#(at.formatted(Self.iso))","cwd":"/work/x"}"#,
            line("u1", nil, at: at, user: "第一问"),
            line("a1", "u1", at: at.addingTimeInterval(1), reply: "第一答"),
            line("u2", "a1", at: at.addingTimeInterval(2), user: "第二问"),
            line("a2", "u2", at: at.addingTimeInterval(3), reply: "第二答"),
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: at.addingTimeInterval(3)], ofItemAtPath: url.path)
        return url
    }

    func backfill(scope: HistoryScope = .all) async {
        let source = services.indexers[.pi]!.events(following: AsyncStream { $0.finish() }, scope: scope)
        let events = AsyncStream<HistoryEvent> { continuation in
            let task = Task {
                for await event in source {
                    continuation.yield(event)
                    if case .backfillFinished = event { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        await services.consumeHistory(events, agent: .pi)
    }

    /// App 开着时那样：先回填，再盯着 `files` 里的
    func indexing(following files: AsyncStream<Set<URL>>) -> Task<Void, Never> {
        Task { [services] in await services.consumeHistory(services.indexers[.pi]!.events(following: files, scope: .all), agent: .pi) }
    }

    func append(_ lines: String..., to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try handle.close()
    }

    /// 库里这个会话的对话到了这几句才往下走
    func shows(_ texts: String..., in sessionID: String) async throws {
        #expect(try await eventually(store, { try $0.chatMessages(of: sessionID).map(\.text) }, until: { $0 == texts }) == texts)
    }

    /// 手机上打开它：等请求办完
    func openOnPhone(_ sessionID: String) async throws -> DeliveryRequest? {
        let request = try await store.requestTranscript(of: try await record(sessionID))
        return try await eventually(store, { try $0.deliveryRequest(request.id) }, until: { $0?.isOpen == false }) ?? nil
    }

    private func live(_ sessionID: String, file: URL) async throws -> CueBridge.Session {
        let session = CueBridge.Session(
            id: "\(sessionID).100", sessionID: sessionID, agent: .pi, sessionFile: file, pid: 100, cwd: URL(filePath: "/work/x", directoryHint: .isDirectory),
            state: .thinking, stateSince: .now)
        try await services.consumeSessionChanges(AsyncStream { continuation in
            continuation.yield(.appeared(session))
            continuation.finish()
        })
        return session
    }

    func record(_ sessionID: String) async throws -> SessionState {
        try #require(try await store.allSessionStates().first { $0.sessionID == sessionID })
    }

    @Test func 近7天活跃的会话写出全部消息_更早的只写摘要_摘要与对话一致() async throws {
        _ = try sessionFile("recent", at: .now.addingTimeInterval(-3_600))
        _ = try sessionFile("old", at: .now.addingTimeInterval(-10 * 86_400))

        await backfill()

        let messages = try await store.chatMessages(of: "recent")
        #expect(messages.map(\.text) == ["第一问", "第一答", "第二问", "第二答"])
        #expect(messages.map(\.role) == [.known(.user), .known(.pi), .known(.user), .known(.pi)])
        #expect(try await store.chatMessages(of: "old").isEmpty)
        for sessionID in ["recent", "old"] {
            let state = try await record(sessionID)
            #expect(state.lastPrompt == "第二问" && state.lastReply == "第二答" && state.pendingPrompt == nil)
        }
    }

    @Test func 七天外的会话按需补写_手机打开时发的请求由这台Mac从会话文件写出对话() async throws {
        let file = try sessionFile("old", at: .now.addingTimeInterval(-10 * 86_400)).realPath
        await backfill()
        try await services.executor.start()
        let (live, files) = AsyncStream<Set<URL>>.makeStream()
        let indexing = indexing(following: live)
        defer { await indexing.stop() }

        #expect(try await openOnPhone("old")?.status == .known(.succeeded))
        #expect(try await store.chatMessages(of: "old").map(\.text) == ["第一问", "第一答", "第二问", "第二答"])
        #expect(try RawDB(services.location.databaseURL).count("sendRecords") == 0)

        try append(line("u3", "a2", at: .now, user: "第三问"), line("a3", "u3", at: .now, reply: "第三答"), to: file)
        files.yield([file])
        try await shows("第一问", "第一答", "第二问", "第二答", "第三问", "第三答", in: "old")
        #expect(try await record("old").lastReply == "第三答")
    }

    @Test func 补写请求还没被领取时再打开会话_不写第二条() async throws {
        _ = try sessionFile("old", at: .now.addingTimeInterval(-10 * 86_400))
        await backfill()
        let session = try await record("old")

        let first = try await services.requestTranscript(of: session)
        let late = first.createdAt.addingTimeInterval(Speech.receiptLimit + 1)
        #expect(Speech.trip(first, at: .always(at: late)).inTransit)
        let again = try await services.requestTranscript(of: session)

        #expect(again.id == first.id)
        #expect(try await store.deliveryRequests(toSession: "old").filter { $0.mode == .known(.transcript) }.count == 1)
    }

    @Test func 检查点作废后从头重读_七天外存着对话的会话也更新已存消息的工具计数() async throws {
        let at = Date.now.addingTimeInterval(-10 * 86_400)
        let directory = rig.piPaths.sessionsDirectory.appending(path: "--work-x--")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "old.jsonl")
        func stamp(_ seconds: Double) -> String { at.addingTimeInterval(seconds).formatted(Self.iso) }
        let lines = [
            #"{"type":"session","version":3,"id":"old","timestamp":"\#(stamp(0))","cwd":"/work/x"}"#,
            line("u1", nil, at: at, user: "跑一下"),
            #"{"type":"message","id":"t1","parentId":"u1","timestamp":"\#(stamp(1))","message":{"role":"assistant","stopReason":"toolUse","content":[{"type":"toolCall","id":"c1","name":"bash","arguments":{"command":"false"}}],"timestamp":2}}"#,
            #"{"type":"message","id":"r1","parentId":"t1","timestamp":"\#(stamp(2))","message":{"role":"toolResult","toolCallId":"c1","toolName":"bash","isError":true,"content":[{"type":"text","text":"exit 1"}],"timestamp":3}}"#,
            line("a1", "r1", at: at.addingTimeInterval(3), reply: "没通过"),
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: at.addingTimeInterval(3)], ofItemAtPath: file.path)
        let stale = ChatMessage(
            sessionID: "old", entryID: "a1", seq: 2, role: .pi, text: "没通过", at: at.addingTimeInterval(3),
            tools: .init(items: [.init(kind: .command, target: "false", failed: true)]), roundStartedAt: at)
        let real = realpath(file.path, nil)!
        defer { free(real) }
        _ = try await store.upsertSessions(
            [SessionUpsert(
                session: IndexedSession(id: "old", path: String(cString: real), cwd: "/work/x", lastActivityAt: at, agent: .pi), checkpoint: Data("旧格式".utf8),
                transcript: SessionTranscript(sessionID: "old", messages: [stale], recap: Recap()), whole: true)],
            host: TestApp.hostID)

        await backfill()

        let reply = try #require(try await store.chatMessages(of: "old").first { $0.role == .known(.pi) })
        #expect(reply.tools?.steps == 1 && reply.tools?.steps == reply.tools?.items.count)
    }

    @Test func 状态变化不改摘要_会话结束后没有进行中的提问() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60))
        try FileManager.default.removeItem(at: file)
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date.now
        try ([
            #"{"type":"session","version":3,"id":"s1","timestamp":"\#(now.formatted(Self.iso))","cwd":"/work/x"}"#,
            line("u1", nil, at: now, user: "做到一半"),
        ].joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let session = try await live("s1", file: file)
        await backfill()
        #expect(try await record("s1").pendingPrompt == "做到一半")

        var idle = session
        idle.state = .settled
        try await services.consumeSessionChanges(AsyncStream { continuation in
            continuation.yield(.stateChanged(idle, from: .thinking))
            continuation.yield(.ended(idle, reason: .closed(reason: "quit")))
            continuation.finish()
        })
        try await StateRecorder(store: store, hostID: TestApp.hostID).end(sessionID: "s1")
        #expect(try await record("s1").pendingPrompt == nil)

        await services.consumeHistory(AsyncStream { continuation in
            continuation.yield(.updated(try! History.index(file: file, agent: .pi, from: nil, files: store.files)))
            continuation.finish()
        }, agent: .pi)
        let ended = try await record("s1")
        #expect(ended.pendingPrompt == nil && ended.state == .known(.ended))
    }

    @Test func 文件追加一条用户消息后_摘要与消息随即可读() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60))
        _ = try await live("s1", file: file)
        let indexer = HistoryIndexer(agent: .pi, paths: AgentPaths(pi: rig.piPaths), files: store.files) { _ in nil }!
        let consuming = Task { await services.consumeHistory(indexer.events(following: AsyncStream { $0.yield([file]) }, scope: .all), agent: .pi) }
        defer { await consuming.stop() }
        _ = try await eventually(store, { try $0.chatMessages(of: "s1").count }, until: { $0 == 4 })

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line("u3", "a2", at: .now, user: "第三问") + "\n").utf8))
        try handle.close()

        _ = try await eventually(store, {
            try $0.chatMessages(of: "s1").last?.text == "第三问" && $0.allSessionStates().first?.pendingPrompt == "第三问"
        }) { $0 }
    }

    /// 读的规则换了，每个会话都从头重读，会话多的 Mac 上要好几分钟
    @Test func 回填途中_在跑的会话写的与新开的会话当场可读_回填完也不丢() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60)), old = 400
        for n in 1...old { _ = try sessionFile("old\(n)", at: .now.addingTimeInterval(-3_600 - Double(n))) }
        try await store.upsertSession(
            IndexedSession(id: "gone", path: "/gone/gone.jsonl", cwd: "/work/x", title: "已删掉的会话", lastActivityAt: .now), host: TestApp.hostID)
        let (running, files) = AsyncStream<Set<URL>>.makeStream()
        files.yield([file])
        let read = Mutex(0), seen = Mutex(false)
        let indexer = HistoryIndexer(agent: .pi, paths: AgentPaths(pi: rig.piPaths), files: store.files) { _ in
            read.withLock { $0 += 1 }
            if !seen.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(30)) }
            return nil
        }!
        let consuming = Task { await services.consumeHistory(indexer.events(following: running, scope: .all), agent: .pi) }
        defer { await consuming.stop() }
        try await eventually("回填开始了") { read.withLock { $0 } > 0 }

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line("u3", "a2", at: .now, user: "第三问") + "\n").utf8))
        try handle.close()
        files.yield([file, try sessionFile("s2", at: .now)])
        _ = try await eventually(store, { try $0.chatMessages(of: "s1").last?.text == "第三问" && $0.chatMessages(of: "s2").count == 4 }) { $0 }
        #expect(read.withLock { $0 } < old)

        seen.withLock { $0 = true }
        let listed = try await eventually(store, { try $0.indexedSessions().map(\.id) }, until: { !$0.contains("gone") })
        #expect(Set(listed).isSuperset(of: ["s1", "s2", "old\(old)"]))
    }

    @Test func 重启后会话重新连上_正在处理的提问仍在() async throws {
        let file = try sessionFile("s1", at: .now.addingTimeInterval(-60))
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line("u3", "a2", at: .now, user: "第三问") + "\n").utf8))
        try handle.close()
        _ = try await live("s1", file: file)
        await backfill()
        #expect(try await record("s1").pendingPrompt == "第三问")

        try services.reconcileLaunch()
        _ = try await live("s1", file: file)

        #expect(try await record("s1").pendingPrompt == "第三问")
    }

    @Test func 一直开着的Mac每天清理一次对话() async throws {
        let old = try sessionFile("old", at: .now.addingTimeInterval(-30 * 86_400))
        await backfill()
        try await store.writeTranscript(try History.index(file: old, agent: .pi, from: nil, files: store.files).transcript)
        #expect(try await store.chatMessages(of: "old").count == 4)

        await keepPrunedFor8Days()

        #expect(try await store.chatMessages(of: "old").isEmpty)
    }
}
#endif
