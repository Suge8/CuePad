#if os(macOS)
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Testing
@testable import CueBridge

/// CuePad 更新后头一次连上旧扩展的 Pi 会话：连上就叫它换新扩展，同一刻把等着的话交进去。交的时候断了，连回来以同一个编号再交（App 的 `DeliveryConfirmation`）。
@MainActor
@Suite(RealAgents.needs(.pi), RealAgents.tiered)
struct RealUpdateSendTests {
    @Test(.tags(.smoke)) func aMessageHandedOverDuringTheExtensionUpgradeLandsExactlyOnce() async throws {
        let shipped = try makeTempDirectory().appending(path: "cuepad-bridge")
        try FileManager.default.copyItem(at: PiExtensionBundle.url, to: shipped)
        let entry = shipped.appending(path: "index.ts"), current = try String(contentsOf: entry, encoding: .utf8)
        try current.replacing(/const EXTENSION_VERSION = \d+;/, with: "const EXTENSION_VERSION = \(PiExtensionBundle.version - 1);")
            .write(to: entry, atomically: true, encoding: .utf8)
        let pi = try await PiProcess(bridgeExtension: shipped)
        defer { pi.stop() }
        let old = Bridge(socketDirectory: pi.paths.socketDirectory)
        try old.start()
        try await eventually("旧 App 认出会话") { !old.sessions.isEmpty }
        let session = old.sessions[0], file = try #require(session.sessionFile)
        try pi.prompt("第一轮")
        try await eventually("第一轮做完") { fileTexts("assistant", in: file).last == "ECHO 第一轮" && old.sessions.first?.state == .settled }
        old.stop()
        try current.write(to: entry, atomically: true, encoding: .utf8)

        let new = Bridge(socketDirectory: pi.paths.socketDirectory), log = ChangeLog(new)
        defer { new.stop() }
        let changes = new.changes()
        try new.start()
        for await change in changes { if case .appeared = change { break } }
        let said = SessionMessage(text: "上线", deliveryID: UUID().uuidString)
        do { try await new.send(said, to: session.id) } catch BridgeError.sessionEnded {}
        try await eventually("换上了新扩展，会话接着连上") { log.ended.map(\.1) == [.reload] && new.session(id: session.id) != nil }
        try await new.send(said, to: session.id)
        try await new.send(said, to: session.id)
        try await eventually("答完") { fileTexts("assistant", in: file).last == "ECHO 上线" }
        #expect(fileTexts("user", in: file) == ["第一轮", "上线"], "同一个编号再交，不会再开一轮")
        #expect(kill(pi.pid, 0) == 0)
    }

    /// 正在重新载入的那一刻去叫醒它：等原来的进程回来，不另起一个
    @Test func wakingASessionWhileItReloadsWaitsForTheSameProcess() async throws {
        let pi = try await PiProcess(), bridge = Bridge(socketDirectory: pi.paths.socketDirectory), log = ChangeLog(bridge)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        try await eventually("桥发现会话") { !bridge.sessions.isEmpty }
        let session = bridge.sessions[0], file = try #require(session.sessionFile)
        try pi.prompt("第一轮")
        try await eventually("第一轮做完") { bridge.sessions.first?.state == .settled && fileTexts("assistant", in: file).last == "ECHO 第一轮" }
        let host = PiRuntime(bridge: bridge, paths: AgentPaths(pi: pi.paths), pi: { pinnedPi.executable })
        let changes = bridge.changes()
        try await bridge.command("/reload", in: session.id)
        for await change in changes { if case .ended = change { break } }
        #expect(bridge.session(id: session.id) == nil)
        let back = try await host.resume(IndexedSession(id: session.sessionID, path: file.path, cwd: pi.cwd.path, lastActivityAt: .now))
        #expect(back == session.id && bridge.sessions.map(\.pid) == [pi.pid])
        #expect(log.ended.map(\.1) == [.reload])
    }
}
#endif
