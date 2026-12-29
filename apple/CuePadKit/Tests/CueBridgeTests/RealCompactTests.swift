#if os(macOS)
import CueTestSupport
import Foundation
import Testing
import CueStore
@testable import CueBridge

@MainActor
@Suite(RealAgents.needs(.pi), RealAgents.tiered)
struct RealCompactTests {
    /// 早先那一轮要比 `keepRecentTokens` 长（Pi 按字数估：每 4 个字一个 token），才有可压缩的
    private let filler = String(repeating: "话", count: 60)

    /// `keepRecentTokens` 很小：两轮对话就有可压缩的；`reserveTokens` 决定自动压缩的阈值（窗口 10 万减去它）。
    private func withRig(reserveTokens: Int = 16_384, _ body: (PiProcess, Bridge, Session) async throws -> Void) async throws {
        let pi = try await PiProcess(settings: ["compaction": ["keepRecentTokens": 10, "reserveTokens": reserveTokens]])
        let bridge = Bridge(socketDirectory: pi.paths.socketDirectory)
        defer { bridge.stop(); pi.stop() }
        try bridge.start()
        try await eventually("桥发现真实 Pi 会话") { !bridge.sessions.isEmpty }
        try await body(pi, bridge, bridge.sessions[0])
    }

    private func compactions(in session: Session) throws -> Int {
        try History.index(file: #require(session.sessionFile), from: nil).messages.filter { $0.role == .known(.system) }.count
    }

    private func holdCompaction(_ pi: PiProcess, failing: Bool = false) -> FakeGate {
        let gate = pi.model.gate()
        pi.model.on({ $0.prompt.hasPrefix("<conversation>\n") || $0.prompt.hasPrefix("# Conversation\n") }) { _ in
            .held(gate, then: failing ? .fail("fake model failure") : .say("摘要"))
        }
        return gate
    }

    private func releaseWhileCompacting(_ gate: FakeGate, _ bridge: Bridge) -> Task<Void, any Error> {
        Task { @MainActor in
            while true {
                try await gate.reached()
                try await eventually("在压缩") { bridge.sessions.first?.state == .compacting }
                gate.open()
            }
        }
    }

    private func reply(_ pi: PiProcess, _ bridge: Bridge, _ text: String) async throws {
        let before = bridge.sessions.first?.stateSince
        try pi.prompt(text)
        try await eventually("这一轮做完") {
            bridge.sessions.first.map { $0.state == .settled && $0.stateSince != before } == true
        }
    }

    @Test func 手动压缩期间说话_停下压缩_以这句开新一轮() async throws {
        try await withRig { pi, bridge, s in
            _ = holdCompaction(pi)
            try await reply(pi, bridge, "第一轮 \(filler)")
            try await reply(pi, bridge, "第二轮")
            let settled = try #require(bridge.sessions.first)
            let log = ChangeLog(bridge)

            let compact = Task { try await bridge.command("/compact", in: s.id) }
            try await eventually("在压缩") { bridge.sessions.first?.state == .compacting }
            let compacting = try #require(bridge.sessions.first)
            #expect(compacting.busySince != nil && compacting.stateSince > settled.stateSince)
            try await bridge.send(SessionMessage(text: "压缩时说的话"), to: s.id)

            try await eventually("这句开的一轮答完") {
                (try? History.index(file: #require(s.sessionFile), from: nil).checkpoint.recap.lastReply) == "ECHO 压缩时说的话"
            }
            try await eventually("那一轮的状态都到了桥上") { log.states.last == .settled && log.states.count >= 4 }
            #expect(try compactions(in: s) == 0, "压缩被停下")
            let states = log.states
            let back = try #require(states.firstIndex(of: .compacting).map { states[($0 + 1)...] }?.first)
            #expect(back == .settled, "先回到压缩前的歇下，再开始那句话的一轮")
            let resumed = try #require(log.changes.compactMap { change -> Session? in
                if case .stateChanged(let session, .compacting) = change { session } else { nil }
            }.first)
            #expect(resumed.stateSince == settled.stateSince && resumed.busySince == nil)
            await #expect(throws: BridgeError.rejected("failed: Compaction cancelled")) { try await compact.value }
        }
    }

    /// 审查（12-27）：他在 Cue 带着的会话里手动压缩，长的要一两分钟，压着时 Cue 的话把它打断了：开轮者还是上一轮的 Cue。
    /// 桥只等 10 秒，他以为没成又按一次，Pi 把前一次取消、这一次也出错，会话一直显示在压
    @Test func 他手动压缩期间Cue的话和再按一次都不打断_压完才办Cue的() async throws {
        try await withRig { pi, bridge, s in
            let gate = holdCompaction(pi), cue = SessionMessage(text: "第二轮", deliveryID: UUID().uuidString, policy: .cue)
            try await reply(pi, bridge, "第一轮 \(filler)")
            try await bridge.send(cue, to: s.id)
            try await eventually("Cue 开的一轮答完") { bridge.sessions.first.map { $0.state == .settled && $0.turnOpener == cue.opener } == true }
            let rested = try #require(bridge.sessions.first)

            let compact = Task { try await bridge.command("/compact", opener: TurnOpener(delivery: UUID(), cue: false), in: s.id) }
            try await gate.reached()
            try await eventually("在压缩") { bridge.sessions.first?.state == .compacting }
            await #expect(throws: BridgeError.rejected(.compacting)) { try await bridge.command("/compact", opener: TurnOpener(delivery: UUID(), cue: false), in: s.id) }
            let next = SessionMessage(text: "接着做", deliveryID: UUID().uuidString, policy: .cue)
            #expect(try await bridge.send(next, to: s.id) == .joined, "收下就回，不占着这条会话的发送")
            await quietPeriod(.milliseconds(300))
            #expect(bridge.sessions.first.map { $0.state == .compacting && $0.turnOpener == cue.opener && $0.stateSince >= rested.stateSince } == true)
            gate.openForever()
            try await compact.value
            try await eventually("压完由它开新一轮") { bridge.sessions.first.map { $0.state == .settled && $0.turnOpener == next.opener } == true }
            #expect(try compactions(in: s) == 1)
        }
    }

    /// 压着时收下的 Cue 的话，他把压缩停了也不丢：不因它开一轮，他下一句开的那一轮读到。
    @Test func 他停下压缩_压着时Cue说的留到他下一句() async throws {
        try await withRig { pi, bridge, s in
            let gate = holdCompaction(pi)
            try await reply(pi, bridge, "第一轮 \(filler)")
            try await reply(pi, bridge, "第二轮")
            let compact = Task { try await bridge.command("/compact", in: s.id) }
            try await gate.reached()
            try await eventually("在压缩") { bridge.sessions.first?.state == .compacting }
            #expect(try await bridge.send(SessionMessage(text: "CUE-WAITS", deliveryID: UUID().uuidString, policy: .cue), to: s.id) == .joined)
            try await bridge.abort(s.id)
            await #expect(throws: BridgeError.rejected("failed: Compaction cancelled")) { try await compact.value }
            await quietPeriod(.milliseconds(300))
            #expect(bridge.sessions.first?.state == .settled && !pi.model.requests.contains { $0.prompt.contains("CUE-WAITS") })
            let his = SessionMessage(text: "第三轮", deliveryID: UUID().uuidString)
            try await bridge.send(his, to: s.id)
            try await eventually("那一轮读到了 Cue 的话") { bridge.sessions.first?.state == .settled && pi.model.requests.contains { String(decoding: $0.body, as: UTF8.self).contains("CUE-WAITS") } }
            #expect(bridge.sessions.first?.turnOpener == his.opener)
        }
    }

    @Test func 手动压缩被停止回到原来的状态与计时_失败报错() async throws {
        try await withRig { pi, bridge, s in
            let gate = holdCompaction(pi, failing: true)
            try await reply(pi, bridge, "第一轮 \(filler)")
            try await reply(pi, bridge, "第二轮")
            let settled = try #require(bridge.sessions.first)
            let log = ChangeLog(bridge)

            let stopping = Task { try await bridge.command("/compact", in: s.id) }
            try await eventually("在压缩") { bridge.sessions.first?.state == .compacting }
            try await bridge.abort(s.id)
            await #expect(throws: BridgeError.rejected("failed: Compaction cancelled")) { try await stopping.value }
            try await eventually("停下后回落") { log.states == [.compacting, .settled] }
            #expect(bridge.sessions.first?.stateSince == settled.stateSince && bridge.sessions.first?.busySince == nil)

            let releasing = releaseWhileCompacting(gate, bridge)
            defer { releasing.cancel() }
            await #expect(throws: BridgeError.self, "压缩失败，命令以失败回") { try await bridge.command("/compact", in: s.id) }
            try await eventually("失败报成出错") { log.states.count == 4 && log.states.last == .error }
            #expect(bridge.sessions.first?.errorMessage?.contains("fake model failure") == true)
            #expect(try compactions(in: s) == 0)
        }
    }

    @Test func 上下文快满时自动压缩_是这一轮里的一档工作中() async throws {
        try await withRig(reserveTokens: 99_000) { pi, bridge, s in
            let gate = holdCompaction(pi)
            try await reply(pi, bridge, "热身 \(filler)")
            let log = ChangeLog(bridge)
            let releasing = releaseWhileCompacting(gate, bridge)
            defer { releasing.cancel() }
            try await reply(pi, bridge, String(repeating: "上下文填充 ", count: 1_000))

            try await eventually("日志记下了") { log.states.last == .settled }
            #expect(log.states.contains(.compacting))
            let working = log.changes.compactMap { change -> Session? in
                if case .stateChanged(let session, _) = change, session.state != .settled { session } else { nil }
            }
            #expect(Set(working.map(\.stateSince)).count == 1, "思考、工具、压缩是同一段工作")
            #expect(try compactions(in: s) == 1)
        }
    }

    @Test func 上下文溢出后压缩再重试_报在压缩_重试成功正常做完() async throws {
        try await withRig { pi, bridge, s in
            let gate = holdCompaction(pi)
            // 上下文里还没有压缩摘要时报上下文溢出（Pi 随即压缩再重试），有了摘要照常回答
            pi.model.on({ $0.prompt == "再说一遍" && !$0.said.contains { $0.contains("compacted into the following summary") } }) { _ in
                .fail("prompt is too long: 120000 tokens > 100000 maximum")
            }
            try await reply(pi, bridge, "热身 \(filler)")
            let log = ChangeLog(bridge)
            let releasing = releaseWhileCompacting(gate, bridge)
            defer { releasing.cancel() }
            try await reply(pi, bridge, "再说一遍")

            try await eventually("日志记下了") { log.states.last == .settled }
            #expect(log.states.contains(.compacting))
            #expect(!log.states.contains { if case .error = $0 { true } else { false } })
            #expect(try compactions(in: s) == 1)
        }
    }
}
#endif
