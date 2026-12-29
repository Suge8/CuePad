#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 模型在回答里写到的文件随那条回答存下：原件之后改了、删了，摆给他看的还是答出时的那份；路径不对的也记下，正文那一处才说得出没取到。
@MainActor
@Suite(RealAgents.needs(.pi), RealAgents.tiered)
struct RealWorkTests {
    @Test func aFileWrittenInTheReplyIsKeptAsItWasWhenTheReplyWasGiven() async throws {
        let fixture = try Fixture(), store = fixture.store
        let pi = try await PiProcess()
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        try await eventually("桥发现真实 Pi 会话") { !bridge.sessions.isEmpty }
        let session = bridge.sessions[0], transcript = try #require(session.sessionFile), page = pi.cwd.appending(path: "demo page.html")
        try "<h1>登录页</h1>".write(to: page, atomically: true, encoding: .utf8)
        func read() async throws {
            let update = try History.index(file: transcript, agent: .pi, from: nil, files: store.files)
            _ = try await store.upsertSessions([SessionUpsert(
                session: IndexedSession(id: session.sessionID, path: transcript.path, cwd: pi.cwd.path, lastActivityAt: .now), checkpoint: nil, transcript: update.transcript,
                whole: true)], host: "mac")
        }

        pi.model.on("给我看看", .say("登录页改好了，点进去试试：\n\n![登录页](demo page.html)\n\n![提示音](\(pi.cwd.path)/beep.m4a)"))
        try pi.prompt("给我看看")
        try await eventually("这一轮落盘") { (try? History.index(file: transcript, from: nil))?.messages.contains { $0.role == .known(.pi) } == true }
        try await read()
        try FileManager.default.removeItem(at: page)
        try await read()

        let works = try await store.previews(of: session.sessionID)
        #expect(works.map(\.title) == ["登录页", "提示音"] && works.map(\.isMissing) == [false, true])
        let kept = try #require(store.files.fileURL(for: works[0].key))
        #expect(try String(contentsOf: kept, encoding: .utf8) == "<h1>登录页</h1>")
    }
}
#endif
