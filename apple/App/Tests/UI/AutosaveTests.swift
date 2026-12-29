import CueStore
import Synchronization
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct AutosaveTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    private final class Gate: Sendable {
        private let opened = AsyncStream<Void>.makeStream()
        private let started = AsyncStream<Void>.makeStream()
        func started() async throws { try await awaitNext("save 开始", from: started.stream) }
        func wait() async {
            started.continuation.yield()
            for await _ in opened.stream { break }
        }
        func open() { opened.continuation.yield() }
    }

    @Test func 编辑正文停手后写进库() async throws {
        let card = try await store.createCard(body: "续费域名")
        let editing = CardEditing(card, workspace: Workspace(services: app.services))

        editing.changed("续费域名\n顺便把证书也续了")

        _ = try await eventually(store, { try $0.card(card.id)?.body }) { $0 == "续费域名\n顺便把证书也续了" }
        withExtendedLifetime(editing) {}
    }

    @Test func 写入在途时离开_等落库_新灵感的字不丢() async throws {
        let workspace = Workspace(services: app.services)
        let card = try await store.createCard(body: "")
        let gate = Gate(), id = card.id, store = store
        let autosave = Autosave(save: {
            await gate.wait()
            try await store.updateCard(id) { $0.body = "刚打的字" }
        }, onError: { _ in })

        autosave.changed()
        try await gate.started()
        workspace.leaveEditing(id, flush: autosave) { UnsavedBody(text: "刚打的字", base: "") }
        await quietPeriod(.milliseconds(200))
        #expect(try await store.card(id) != nil, "写入还没落库，离开不能先把它当空白删掉")
        gate.open()

        _ = try await eventually(store, { try $0.card(id)?.body }) { $0 == "刚打的字" }
        await quietPeriod(.milliseconds(200))
        #expect(try await store.card(id)?.body == "刚打的字")
    }

    @Test func 写失败后离开再试一次_仍失败就报错不删() async throws {
        struct Boom: Error {}
        let workspace = Workspace(services: app.services)
        let card = try await store.createCard(body: "")
        let id = card.id, store = store
        let attempts = Mutex(0), failures = Mutex(0)
        let autosave = Autosave(save: {
            let attempt = attempts.withLock { $0 += 1; return $0 }
            if attempt != 2 { throw Boom() }
            try await store.updateCard(id) { $0.body = "刚打的字" }
        }, onError: { _ in failures.withLock { $0 += 1 } })

        autosave.changed()
        try await eventually("停手触发的写入失败了") { failures.withLock { $0 } == 1 }
        workspace.leaveEditing(id, flush: autosave) { UnsavedBody(text: "刚打的字", base: "") }
        _ = try await eventually(store, { try $0.card(id)?.body }) { $0 == "刚打的字" }

        let blank = try await store.createCard(body: "")
        let failing = Autosave(save: { throw Boom() }, onError: { _ in })
        failing.changed()
        workspace.leaveEditing(blank.id, flush: failing) { UnsavedBody(text: "写不进去", base: "") }
        try await eventually("报了错") { workspace.notice?.isError == true }
        #expect(try await store.card(blank.id) != nil)

        try await eventually("字被带着") { workspace.unsavedBodies[blank.id]?.text == "写不进去" }
        let reopened = CardEditing(try #require(try await store.card(blank.id)), workspace: workspace)
        #expect(reopened.text == "写不进去")
        _ = try await eventually(store, { try $0.card(blank.id)?.body }) { $0 == "写不进去" }
        #expect(workspace.unsavedBodies[blank.id] == nil, "接手了就不再另留一份")
        withExtendedLifetime(reopened) {}
    }

    @Test func 写失败的字再打开_正文没变接回_正文被别处改了合到一起() async throws {
        struct Boom: Error {}
        let workspace = Workspace(services: app.services)
        let store = store
        func fail(_ card: Card, typing text: String) async throws {
            let failing = Autosave(save: { throw Boom() }, onError: { _ in })
            failing.changed()
            workspace.leaveEditing(card.id, flush: failing) { UnsavedBody(text: text, base: card.body) }
            try await eventually("字被带着") { workspace.unsavedBodies[card.id]?.text == text }
        }
        let pinned = try await store.createCard(body: "原文")
        try await fail(pinned, typing: "原文加我的字")
        try await store.updateCard(pinned.id) { $0.isPinned = true }
        let first = CardEditing(try #require(try await store.card(pinned.id)), workspace: workspace)
        #expect(first.text == "原文加我的字")

        let edited = try await store.createCard(body: "原文")
        try await fail(edited, typing: "原文\n我加的字")
        try await store.updateCard(edited.id) { $0.body = "别处改的" }
        let second = CardEditing(try #require(try await store.card(edited.id)), workspace: workspace)
        try await eventually("两边的都在") { second.text == "别处改的\n我加的字" }
        #expect(try await store.card(edited.id)?.body == "别处改的\n我加的字")
        withExtendedLifetime([first, second]) {}
    }

    private nonisolated static let script = "# 脚本\n\n1. 第一句\n2. 第二句\n3. 第三句"
    private nonisolated static let revised = "# 脚本\n\n1. 第一句\n2. 第二句\n3. 会话改的\n4. 会话加的"

    @Test func 打开着没改过_别处更新了就跟着换_打一个字再删掉也不写回旧的() async throws {
        let card = try await store.createCard(body: Self.script)
        let editing = CardEditing(card, workspace: Workspace(services: app.services))
        try await store.updateCard(card.id) { $0.body = Self.revised }
        // 换上新内容之前一直在打一个字、删掉：每一步写入在途时都有一份旧字排着
        while editing.text != Self.revised {
            let now = editing.text
            editing.changed(now + "x")
            editing.changed(now)
            await Task.yield()
        }
        editing.leave()
        await quietPeriod(.milliseconds(300))
        #expect(try await store.card(card.id)?.body == Self.revised)
    }

    @Test(arguments: [false, true])
    func 正在改时别处也改了_两边的字都在(sameLine: Bool) async throws {
        let workspace = Workspace(services: app.services)
        let card = try await store.createCard(body: Self.script)
        let editing = CardEditing(card, workspace: workspace)
        let mine = Self.script.replacing(sameLine ? "第三句" : "第一句", with: "我改的")
        editing.changed(mine)
        try await store.updateCard(card.id) { $0.body = Self.revised }
        editing.leave()
        let merged = sameLine ? "# 脚本\n\n1. 第一句\n2. 第二句\n3. 我改的" : "# 脚本\n\n1. 我改的\n2. 第二句\n3. 会话改的\n4. 会话加的"
        _ = try await eventually(store, { try $0.card(card.id)?.body }) { $0 == merged }
        #expect(try await store.conflicts().map(\.copy.body) == (sameLine ? [Self.revised] : []))
    }

    @Test func 只有标题的任务_别处改名就跟上_写细节不多出两个版本() async throws {
        let task = try await store.createTask("旧名字")
        let editing = CardEditing(task, titled: true, workspace: Workspace(services: app.services))
        try await store.updateCard(task.id) { $0.body = "新名字" }
        try await eventually("跟上改名") { editing.text == "新名字\n" }
        editing.changed("新名字\n补的细节")
        editing.leave()
        _ = try await eventually(store, { try $0.card(task.id)?.body }) { $0 == "新名字\n补的细节" }
        #expect(try await store.conflicts().isEmpty)
    }
}
