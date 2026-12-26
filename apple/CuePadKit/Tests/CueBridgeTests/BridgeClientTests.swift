#if os(macOS)
import CueTestSupport
import Foundation
import Observation
import Testing
import CueStore
@testable import CueBridge

@MainActor
struct BridgeClientTests {
    let dir: URL
    let bridge: Bridge

    init() throws {
        dir = try makeTempDirectory()
        bridge = Bridge(socketDirectory: dir)
    }

    private func session(_ id: String) -> Session? { bridge.sessions.first { $0.id == id } }

    // MARK: 增量更新

    private let sonnet = FakeExtension.WireModel(provider: "anthropic", id: "sonnet", name: "Sonnet", thinking: ["off", "low", "medium"])
    private let opus = FakeExtension.WireModel(provider: "anthropic", id: "opus", name: "Opus", thinking: ["off", "high", "max"])

    @Test func infoCarriesOnlyWhatChangedAndLeavesTheRest() async throws {
        let compactCommand = FakeExtension.WireCommand(name: "compact", description: "压缩", source: "builtin", hint: nil)
        let ext = FakeExtension(directory: dir, options: .init(model: sonnet, thinking: "low", models: [sonnet, opus], context: (tokens: 1, window: 100), commands: [compactCommand]))
        try ext.start()
        try bridge.start()
        try await eventually("hello 带全部") { session(ext.id)?.commands.count == 1 }

        ext.sendInfo(["context": ["tokens": 50, "window": 100]])
        try await eventually("只有上下文变了") { session(ext.id)?.context?.tokens == 50 }
        let kept = try #require(session(ext.id))
        #expect(kept.availableModels.count == 2 && kept.commands.count == 1 && kept.model?.key.id == "sonnet" && kept.thinking == .known(.low))

        ext.sendInfo(["name": "改名了"])
        try await eventually("会话名变了") { session(ext.id)?.name == "改名了" }
        #expect(session(ext.id)?.context?.tokens == 50 && session(ext.id)?.availableModels.count == 2)

        ext.sendInfo(["model": NSNull(), "thinking": NSNull()])
        try await eventually("带 null 的清空") { session(ext.id)?.model == nil && session(ext.id)?.thinking == nil }
        #expect(session(ext.id)?.availableModels.count == 2 && session(ext.id)?.commands.count == 1)
    }

    // MARK: 结束与残留清理

    @Test func reloadWhoseNewSocketIsSeenBeforeTheOldConnectionDropsStillReconnects() async throws {
        let old = FakeExtension(directory: dir)
        try old.start()
        try bridge.start()
        let log = ChangeLog(bridge)
        try await eventually("appeared") { session(old.id) != nil }

        let reloaded = FakeExtension(directory: dir, sessionID: old.sessionID)
        try reloaded.start()
        let marker = FakeExtension(directory: dir)
        try marker.start()
        try await eventually("标记会话出现") { session(marker.id) != nil }

        old.sendRaw(#"{"t":"bye","reason":"reload"}"#)
        old.crash()
        try await eventually("旧连接以 reload 结束") { log.ended.contains { $0.0.id == old.id && $0.1 == .closed(reason: "reload") } }
        try await eventually("同一会话重新连上") { session(old.id) != nil && reloaded.connectionCount == 1 }
    }

    @Test func staleSocketsOfDeadProcessesAreRemovedWhileUnlistenedOnesOfLiveProcessesAreKept() async throws {
        let pending = dir.appending(path: "\(UUID().uuidString.lowercased()).\(getpid()).sock")
        let stale = dir.appending(path: "\(UUID().uuidString.lowercased()).\(try await deadPid()).sock")
        try FakeExtension.makeStaleSocket(at: pending)
        try FakeExtension.makeStaleSocket(at: stale)
        try bridge.start()
        try await eventually("扫描已发生：属主已死的残留被删") { fileGone(stale) }
        #expect(!fileGone(pending))
        #expect(bridge.sessions.isEmpty)
    }

    // MARK: 安全

    @Test func theSocketDirectoryIsOwnerOnlyAndAnInsecureOneIsRefused() throws {
        let fresh = dir.appending(path: "sub")
        try Bridge(socketDirectory: fresh).start()
        var st = stat()
        #expect(lstat(fresh.path, &st) == 0 && st.st_mode & 0o777 == 0o700 && st.st_uid == getuid())

        chmod(dir.path, 0o755)
        #expect(throws: BridgeError.self) { try bridge.start() }
    }

    @Test func doesNotConnectToASocketOthersCouldWriteTo() async throws {
        let path = dir.appending(path: "\(UUID().uuidString.lowercased()).\(getpid()).sock")
        let listener = try FakeExtension.boundSocket(at: path)
        defer { close(listener) }
        #expect(listen(listener, 8) == 0 && chmod(path.path, 0o666) == 0)
        let marker = dir.appending(path: "\(UUID().uuidString.lowercased()).\(try await deadPid()).sock")
        try FakeExtension.makeStaleSocket(at: marker)
        try bridge.start()
        try await eventually("扫描已发生：属主已死的残留被删") { fileGone(marker) }
        var pending = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        #expect(poll(&pending, 1, 0) == 0)
    }

    // MARK: 协议兼容

    @Test func aCorruptedMessageDropsTheConnectionAsIncompatibleAndAReloadConnectsAgain() async throws {
        let ext = FakeExtension(directory: dir)
        try ext.start()
        try bridge.start()
        try await eventually("appeared") { session(ext.id) != nil }
        ext.sendRaw(#"{"t":"state","state":{"kind":"warp-drive"}}"#)
        try await eventually("被判为不兼容并断开") { bridge.sessions.isEmpty }

        ext.crash()
        let reloaded = FakeExtension(directory: dir, sessionID: ext.sessionID)
        try reloaded.start()
        try await eventually("重载后的会话连上") { session(ext.id) != nil && reloaded.connectionCount == 1 }
    }

    // MARK: 命令

    @Test func pendingSendFailsWhenSessionEndsBeforeAck() async throws {
        let ext = FakeExtension(directory: dir)
        ext.onCommand = { _, _ in nil }
        try ext.start()
        try bridge.start()
        try await eventually("appeared") { session(ext.id) != nil }
        let pending = Task { try await bridge.send(SessionMessage(text: "x"), to: ext.id) }
        try await eventually("命令到达") { !ext.commands.isEmpty }
        ext.crash()
        await #expect(throws: BridgeError.sessionEnded) { try await pending.value }
    }

    // MARK: 别的会话问的话

    @Test func aPeerQuestionIsNotHandedToASessionThatStartedATurnAfterItWasAsked() async throws {
        let ext = FakeExtension(directory: dir)
        try ext.start()
        try bridge.start()
        try await eventually("appeared") { session(ext.id) != nil }
        let asked = Date.now.addingTimeInterval(-60)
        ext.setState(["kind": "thinking"])
        ext.setState(["kind": "idle"])
        try await eventually("问之后跑完一轮歇下") { session(ext.id)?.state == .settled && (session(ext.id)?.turnStartedAt ?? .distantPast) > asked }
        let question = { (at: Date) in SessionMessage(text: "在吗？", deliveryID: UUID().uuidString, policy: .peer(askedAt: at)) }
        await #expect(throws: BridgeError.rejected("moved_on")) { try await bridge.send(question(asked), to: ext.id) }
        #expect(!ext.commands.contains { $0.json["t"] as? String == "send" }, "没交给扩展")
        try await bridge.send(question(.now), to: ext.id)
        #expect(ext.commands.contains { $0.json["t"] as? String == "send" }, "问在这一轮之后的照常交出")
    }

    // MARK: 分格观察

    @Test func lookingUpOneSessionIsNotNotifiedByAnotherSessionsChanges() async throws {
        let first = FakeExtension(directory: dir)
        try first.start()
        try bridge.start()
        try await eventually("先出现的会话被发现") { session(first.id) != nil }
        let second = FakeExtension(directory: dir)
        try second.start()
        try await eventually("后出现的会话被发现") { session(second.id) != nil }

        let notified = Flag()
        withObservationTracking { _ = bridge.session(sessionID: second.sessionID) } onChange: { notified.value = true }

        first.setState(["kind": "thinking"])
        try await eventually("别的会话的状态到了桥上") { session(first.id)?.state == .thinking }
        #expect(!notified.value)

        second.setState(["kind": "thinking"])
        try await eventually("它自己的变化通知到读它的人") { notified.value }
    }
}

private final class Flag: @unchecked Sendable {
    nonisolated(unsafe) var value = false
}
#endif
