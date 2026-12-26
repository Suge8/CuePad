#if os(macOS)
@testable import CueBridge
import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SessionLifecycleTests {
    let app = TestApp()
    var store: CueStore { app.services.store }

    private func record() async throws -> SessionState {
        try await StateRecorder(store: store, hostID: TestApp.hostID).update(
            sessionID: "atlas", state: .settled, title: "/", directory: "/")
        return try #require(try await store.allSessionStates().first)
    }

    private let luna = ModelKey(provider: "openai", id: "luna")

    /// 一条睡着的历史会话，投递在这台 Mac 上照常执行。
    private func asleep() async throws -> SessionState {
        try FileManager.default.createDirectory(at: app.directory, withIntermediateDirectories: true)
        let file = app.directory.appending(path: "atlas.jsonl")
        try await store.upsertSession(
            IndexedSession(id: "atlas", path: file.path, cwd: app.directory.path, title: "atlas", lastActivityAt: .now), host: TestApp.hostID)
        try await app.runtimeRecorder(on: TestApp.hostID).update(sessionID: "atlas", state: .ended, title: "atlas")
        try await app.services.executor.start()
        return try #require(try await store.sessionState("atlas"))
    }

    private func choose(_ config: SessionConfig, for session: SessionState) async throws {
        let request = try await app.services.configure(config, for: SessionAddress(session))
        #expect(try await store.outcome(of: request).status == .known(.succeeded))
    }

    /// 12-26：只在睡着的会话里换了个模型，它就被叫醒、在看板上冒出一件"进行中"。
    @Test func 睡着的会话换模型_只记下不叫醒它_谁叫醒它都先换好再说() async throws {
        let session = try await asleep()
        try await choose(SessionConfig(model: luna), for: session)
        try await choose(SessionConfig(thinking: .high), for: session)
        let chosen = try #require(try await store.sessionState("atlas"))
        #expect(app.host.calls.isEmpty && chosen.state == .known(.ended), "没说话就叫醒了它")
        #expect(chosen.model?.key == luna && chosen.thinking == .known(.high), "各处显示的就是选好的")
        #expect(try await store.tasks(.todo, .inProgress).flatMap(\.tasks).isEmpty)

        let said = try await store.speak("接着做", to: "atlas", host: TestApp.hostID)
        #expect(try await store.outcome(of: said).status == .known(.succeeded))
        let received = try #require(app.host.extensions["atlas"]).handled
        #expect(received.compactMap { $0["t"] as? String } == ["config", "send"])
        #expect(received.first?["model"] as? [String: String] == ["provider": "openai", "id": "luna"] && received.first?["thinking"] as? String == "high")
        let more = try await store.speak("再接着做", to: "atlas", host: TestApp.hostID)
        #expect(try await store.outcome(of: more).status == .known(.succeeded))
        #expect(app.host.extensions["atlas"]?.received == ["config", "send", "send"], "换上了就不再换")
        await app.services.executor.beginStop()()
    }

    private func refuseLuna() {
        app.host.behaviors["atlas"] = { ext in
            let previous = ext.onCommand
            ext.onCommand = { connection, command in
                (command["model"] as? [String: String])?["id"] == "luna" ? ["ok": false, "error": "unknown_model"] : previous(connection, command)
            }
        }
    }

    /// 审查（12-27）：头一句因为换不成被拦下，会话却醒着：排着的第二句照旧模型发了出去，页上显示的也成了旧模型。
    @Test func 睡着时选的模型换不成_排着的几句都不发_会话当没醒过_改选能用的就照它说() async throws {
        let session = try await asleep(), changes = app.bridge.changes()
        let recording = Task { try await app.services.consumeSessionChanges(changes) }
        defer { recording.cancel() }
        refuseLuna()
        try await choose(SessionConfig(model: luna, thinking: .high), for: session)
        await app.services.executor.beginStop()()
        let queued = [
            try await store.speak("接着做", to: "atlas", host: TestApp.hostID), try await store.speak("还有这个文件", to: "atlas", host: TestApp.hostID),
        ]
        try await app.services.executor.start()
        for said in queued {
            let result = try await store.outcome(of: said)
            #expect(result.status == .known(.failed) && result.failure?.contains("没换成选好的模型设置") == true, "\(String(describing: result.failure))")
        }
        let left = try #require(try await store.sessionState("atlas"))
        #expect(app.bridge.sessions.isEmpty && left.state == .known(.ended) && left.model?.key == luna)

        try await choose(SessionConfig(model: ModelKey(provider: "openai", id: "sol")), for: session)
        let said = try await store.speak("接着做", to: "atlas", host: TestApp.hostID)
        #expect(try await store.outcome(of: said).status == .known(.succeeded))
        let received = try #require(app.host.extensions["atlas"]).handled
        #expect(received.compactMap { $0["t"] as? String } == ["config", "send"])
        #expect((received[0]["model"] as? [String: String])?["id"] == "sol" && received[0]["thinking"] as? String == "high", "一起选的思考强度还在")
        await app.services.executor.beginStop()()
    }

    /// 审查（12-27）：叫醒途中 CuePad 退了，Pi 的进程还活着。重开接回来的仍不算醒，选好的没丢，说话前先换好。
    @Test func 叫醒途中CuePad退了_重开接回的进程还不算醒_换好再说() async throws {
        let session = try await asleep()
        try await choose(SessionConfig(model: luna), for: session)
        app.bridge.waking = []
        try app.services.reconcileLaunch()
        let changes = app.bridge.changes()
        let recording = Task { try await app.services.consumeSessionChanges(changes) }
        defer { recording.cancel() }
        let ext = try await app.host.connect("atlas", cwd: app.directory.path)

        let said = try await store.speak("接着做", to: "atlas", host: TestApp.hostID)
        #expect(try await store.outcome(of: said).status == .known(.succeeded))
        #expect(ext.received == ["config", "send"])
        await app.services.executor.beginStop()()
    }

    /// 出错的会话睡着后，"重试"还在：点了叫醒它，照睡着时选的模型重跑；没换成就还在那里，改选了再点。
    @Test func 出错后睡着的会话_换个模型再重试_换不成时还能再试() async throws {
        _ = try await asleep()
        let changes = app.bridge.changes()
        let recording = Task { try await app.services.consumeSessionChanges(changes) }
        defer { recording.cancel() }
        try await app.runtimeRecorder(on: TestApp.hostID).update(sessionID: "atlas", state: .error, detail: "fetch failed", failure: .network, title: "atlas")
        let session = try #require(try await store.sessionState("atlas"))
        refuseLuna()
        try await choose(SessionConfig(model: luna), for: session)
        let refused = try await app.services.retry(session)
        #expect(try await store.outcome(of: refused).status == .known(.failed))
        let left = try #require(try await store.sessionState("atlas"))
        #expect(SessionRescue.of(left) == .retry && left.detail == "fetch failed")

        try await choose(SessionConfig(model: ModelKey(provider: "openai", id: "sol")), for: session)
        let again = try await app.services.retry(session)
        #expect(try await store.outcome(of: again).status == .known(.succeeded))
        #expect(app.host.extensions["atlas"]?.received == ["config", "retry"])
        await app.services.executor.beginStop()()
    }

    @Test func 结束同一会话的所有宿主_不按名字或目录隐藏外部RPC() async throws {
        let first = try await app.host.connect("atlas", cwd: "/")
        let other = FakeExtension(
            directory: app.socketDirectory, sessionID: "atlas", pid: Int32.max - 1,
            options: .init(cwd: "/"))
        other.onCommand = { [weak other] _, command in
            if command["t"] as? String == "end" { other?.closeAfterReply(bye: "quit") }
            return ["ok": true]
        }
        try other.start()
        defer { other.crash() }
        try await eventually("两个宿主都可见") { app.bridge.sessions.count == 2 }
        let session = try await record()
        try await app.services.executor.start()

        await Workspace(services: app.services).end(session)
        let request = try #require(try await store.deliveryRequests(toSession: "atlas").last)
        #expect(try await store.outcome(of: request).status == .known(.succeeded))
        #expect(app.bridge.sessions.isEmpty)
        #expect(first.received == ["end"] && other.received == ["end"])
        #expect(try await store.allSessionStates().first?.state == .known(.ended))
    }

    @Test(arguments: ["quit", "reload", "disconnect"])
    func 结束ACK只算受理_只有退出告别才能完成(reason: String) async throws {
        let ext = try await app.host.connect("atlas", cwd: "/")
        ext.onCommand = { _, _ in ["ok": true] }
        let session = try await record()
        try await app.services.executor.start()

        await Workspace(services: app.services).end(session)
        let request = try #require(try await store.deliveryRequests(toSession: "atlas").last)
        try await eventually("结束已交给宿主") { ext.received.contains("end") }
        #expect(try await store.deliveryRequest(request.id)?.isOpen == true)
        #expect(try await store.allSessionStates().first?.state != .known(.ended))
        if reason == "disconnect" { ext.crash() } else { ext.close(bye: reason) }

        let result = try await store.outcome(of: request)
        #expect(result.status == (reason == "quit" ? .known(.succeeded) : .known(.unconfirmed)))
        #expect(try await store.allSessionStates().first?.state == (reason == "quit" ? .known(.ended) : .known(.settled)))
    }
}

@Suite(.releasesLibraries)
struct CueSendGuardTests {
    private final class Peer: SessionLink {
        var messages: [SessionMessage] = []
        func send(_ message: SessionMessage, in _: Session.ID) async throws { messages.append(message) }
    }

    @Test func Cue的话只插进Cue开的那一轮() async throws {
        let app = TestApp()
        let live = Session(
            id: "claude-peer", sessionID: "claude-session", agent: .claudeCode, sessionFile: nil, pid: 0, cwd: app.directory, state: .thinking, stateSince: .now)
        let peer = Peer()
        app.bridge.attach(live, via: peer)
        let cue = SessionMessage(text: "顺便跑一遍 lint", deliveryID: UUID().uuidString, policy: .cue)
        func opened(cue: Bool) { app.bridge.update(live.id) { $0.turnOpener = TurnOpener(delivery: UUID(), cue: cue) } }

        await #expect(throws: BridgeError.rejected("unconfirmed_turn")) { try await app.bridge.send(cue, to: live.id) }
        opened(cue: false)
        await #expect(throws: BridgeError.rejected("user_turn")) { try await app.bridge.send(cue, to: live.id) }
        opened(cue: true)
        try await app.bridge.send(cue, to: live.id)
        #expect(peer.messages.map(\.text) == ["顺便跑一遍 lint"])
    }
}

#endif
