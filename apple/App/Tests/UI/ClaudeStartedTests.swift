#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Synchronization
import Testing
@testable import CuePad

/// Claude Code 开跑约 100 毫秒后才把那句写进会话文件，假模型一问就答，能赶在写下之前动手、断掉。
/// 机器一忙就赶不上，所以问到模型那一刻锁住会话文件，断了才解开。
@Suite(.releasesLibraries, .enabled(if: PinnedAgent.claude.uncovered == nil, Comment(rawValue: PinnedAgent.claude.uncovered ?? "")), .timeLimit(.minutes(4)))
@MainActor
struct ClaudeStartedTests {
    @Test(arguments: [false, true])
    func 已经动手_还没记下就被强杀_不再交_由他决定(cue: Bool) async throws {
        try await ClaudeRig.run { rig in
            let store = rig.store, ran = rig.work.appending(path: "ran"), first = rig.work.appending(path: "first")
            @Sendable nonisolated func holds(_ request: FakeRequest, _ mark: String) -> Bool { String(decoding: request.body, as: UTF8.self).contains(mark) }
            @Sendable nonisolated func run(_ command: String) -> FakeReply { .call("Bash", ["command": command, "description": "work"]) }
            let file = Mutex("")
            // 这条命令的父进程就是 Claude Code
            rig.model.on({ !$0.tools.isEmpty && holds($0, "DO-IT") }) { _ in
                let path = file.withLock { $0 }
                chflags(path, UInt32(UF_IMMUTABLE))
                return run("echo ran >> ran; kill -9 $PPID; chflags nouchg '\(path)'")
            }
            rig.model.on({ !$0.tools.isEmpty && holds($0, "BUSY") && !holds($0, "DO-IT") }) { $0.step == 0 ? run("touch first; sleep 2") : .say("done") }

            let id = try await rig.runtime.open(in: rig.work, launchToken: "hosted", name: nil, model: nil, thinking: nil)
            let session = try #require(rig.bridge.session(id: id)), sessionID = session.sessionID, target = AgentTarget(session: sessionID)
            file.withLock { $0 = session.sessionFile!.path }
            @MainActor func allow() async throws {
                guard let live = rig.bridge.session(sessionID: sessionID), let prompt = live.question?.promptID else { return }
                try await rig.bridge.answer(.confirmed(true), to: prompt, in: live.id)
            }
            await Workspace(services: rig.services).send(cue ? "BUSY" : "开场", to: target).value
            try await eventually(cue ? "在跑头一步" : "开场答完") {
                try await allow()
                return cue ? FileManager.default.fileExists(atPath: first.path) : rig.bridge.session(sessionID: sessionID)?.state == .settled && rig.model.requests.contains { holds($0, "开场") }
            }
            if cue {
                let state = try #require(try await store.sessionState(sessionID))
                _ = try await store.requestDelivery("DO-IT", to: state.target, on: TestApp.hostID, cue: true)
            } else {
                await Workspace(services: rig.services).send("DO-IT", to: target).value
            }
            let request = try #require(try await store.deliveryRequests(toSession: sessionID).last { $0.content.contains("DO-IT") })
            let waiting = Task { try await store.outcome(of: request) }
            try await eventually("动手了") {
                try await allow()
                return FileManager.default.fileExists(atPath: ran.path)
            }
            let result = try await waiting.value
            await quietPeriod(.seconds(3))
            let times = try String(contentsOf: ran, encoding: .utf8).split(separator: "\n").count
            let recorded = try await store.chatMessages(of: sessionID).contains { $0.deliveryID == request.id }
            #expect(times == 1, "做了 \(times) 遍")
            #expect(!recorded)
            #expect(result.status == .known(.unconfirmed) && result.reason == DeliveryRequest.startedReason, "\(result.status)「\(result.reason?.text ?? "")」")
            #expect(rig.bridge.session(sessionID: sessionID) == nil, "不为它叫醒会话")
        }
    }
}
#endif
