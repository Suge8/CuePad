#if os(macOS)
@testable import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct SessionNamingTests {
    let app = TestApp()
    var store: CueStore { app.services.store }
    nonisolated static let first = "帮我看看登录页为什么白屏"
    nonisolated static let suggested = "修复登录页白屏"

    final class NamingLink: SessionLink {
        weak var bridge: Bridge?
        var able = true
        var reply: Result<String, any Error> = .success(SessionNamingTests.suggested)
        var held = false
        private(set) var asked: [String] = []
        private(set) var renamed: [String] = []
        private var waiting: CheckedContinuation<Void, Never>?

        func writesLines(_ id: Session.ID) -> Bool { able }

        func write(_ line: OneLiner, from text: String, by writer: LineWriter, in id: Session.ID) async throws -> String {
            asked.append(text)
            if held { await withCheckedContinuation { waiting = $0 } }
            return try reply.get()
        }

        func configure(_ config: SessionConfig, in id: Session.ID) async throws {
            guard config.fast == nil else { throw BridgeError.unsupported }
            guard let name = config.name else { return }
            renamed.append(name)
            bridge?.update(id) { $0.name = name }
        }

        func release() {
            waiting?.resume()
            waiting = nil
        }
    }

    private func live(_ link: NamingLink, until stop: () async throws -> Void) async throws {
        let events = app.bridge.changes()
        let consume = Task { try await app.services.consumeSessionChanges(events) }
        link.bridge = app.bridge
        var session = Session(
            id: "p1.1", sessionID: "p1", agent: .pi, sessionFile: nil, pid: 1, cwd: app.directory, 
            state: .settled, stateSince: .now)
        session.firstMessage = Self.first
        app.bridge.attach(session, via: link)
        try await stop()
        consume.cancel()
        _ = await consume.result
    }

    private func shown() async throws -> String? {
        try await store.sessionItems(sessionIDs: ["p1"])["p1"]?.name(at: app.services.speech).title
    }

    @Test func 会话有了第一句话_起好的短名成了会话名() async throws {
        let link = NamingLink()
        try await live(link) {
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"]?.state.title }) { $0 == Self.suggested }
            #expect(link.asked == [Self.first])
            #expect(link.renamed == [Self.suggested], "它那件事没起名：只起名，不对齐")
            #expect(try await shown() == Self.suggested)
        }
    }

    /// 接上时它那件事已有名字：只对齐到任务名，不自动起名（对齐与起名按"这条会话该叫什么"一处判定互斥，不靠谁先跑完）。
    @Test func 接上时它那件事有名字_只对齐_不起名() async throws {
        let task = try await Workspace(services: app.services).createTask("登录白屏", in: Project.defaultID)
        try await app.runtimeRecorder(on: TestApp.hostID).update(sessionID: "p1", state: .settled, title: "p1", directory: app.directory.path)
        try await store.bindSession("p1", to: task.id)
        let link = NamingLink()
        try await live(link) {
            try await eventually("对齐到任务名") { link.renamed == ["登录白屏"] }
            await quietPeriod(.milliseconds(300))
            #expect(link.asked.isEmpty, "有名字的事不再让 Agent 起名")
            #expect(link.renamed == ["登录白屏"])
        }
    }

    @Test func 起名时绑上的任务有了标题_不写回_名字是任务标题() async throws {
        let link = NamingLink()
        link.held = true
        try await live(link) {
            try await eventually("开始起名") { !link.asked.isEmpty }
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"] != nil }) { $0 }
            let task = try await Workspace(services: app.services).createTask("登录白屏", in: Project.defaultID)
            try await store.bindSession("p1", to: task.id)
            link.release()
            await quietPeriod(.milliseconds(300))
            #expect(!link.renamed.contains(Self.suggested), "写回前再核对一遍：任务标题为准")
            #expect(try await store.sessionItems(sessionIDs: ["p1"])["p1"]?.state.title != Self.suggested)
            #expect(try await shown() == "登录白屏")
        }
    }

    @Test func 起名时你先改了名_不盖过你起的() async throws {
        let link = NamingLink()
        link.held = true
        try await live(link) {
            try await eventually("开始起名") { !link.asked.isEmpty }
            let state = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"]?.state }) { $0 != nil }
            try await app.services.rename(try #require(state), to: "我起的名字")
            link.release()
            await quietPeriod(.milliseconds(300))
            #expect(!link.renamed.contains(Self.suggested), "发过改名就不写起好的名字")
            #expect(try await store.sessionItems(sessionIDs: ["p1"])["p1"]?.state.title != Self.suggested)
        }
    }

    @Test func 绑着有标题的任务_不起名() async throws {
        let link = NamingLink()
        link.able = false
        try await live(link) {
            let task = try await Workspace(services: app.services).createTask("登录白屏", in: Project.defaultID)
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"] != nil }) { $0 }
            try await store.bindSession("p1", to: task.id)
            link.able = true
            app.bridge.update("p1.1") { $0.detail = "又说了一句" }
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"]?.state.detail }) { $0 == "又说了一句" }
            await quietPeriod(.milliseconds(300))
            #expect(link.asked.isEmpty)
            #expect(try await shown() == "登录白屏")
        }
    }

    @Test func 这家此刻起不了_能起了再起() async throws {
        let link = NamingLink()
        link.able = false
        try await live(link) {
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"] != nil }) { $0 }
            #expect(link.asked.isEmpty)
            link.able = true
            app.bridge.update("p1.1") { $0.detail = "换上了新扩展" }
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"]?.state.title }) { $0 == Self.suggested }
            #expect(link.asked == [Self.first])
        }
    }

    @Test func 起名失败_保持第一句话_不再试() async throws {
        let link = NamingLink()
        link.reply = .failure(BridgeError.rejected("failed: timeout"))
        try await live(link) {
            try await eventually("起过一次") { link.asked.count == 1 }
            app.bridge.update("p1.1") { $0.detail = "又说了一句" }
            _ = try await eventually(store, { try $0.sessionItems(sessionIDs: ["p1"])["p1"]?.state.detail }) { $0 == "又说了一句" }
            await quietPeriod(.milliseconds(300))
            #expect(link.asked.count == 1)
            #expect(try await shown() == Self.first)
        }
    }
}
#endif
