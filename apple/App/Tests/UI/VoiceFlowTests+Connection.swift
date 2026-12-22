#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

extension VoiceFlowTests {
    @Test(arguments: ["permission", "login", "quota", "codex"])
    func 连接失败提供原因与重连_修好条件后同一入口恢复(kind: String) async throws {
        let (app, fixture) = try await setup()
        defer { fixture.call.hangUp() }
        if kind == "permission" { fixture.media.denied = true }
        if kind == "login" { fixture.access = { throw CodexAccessError.signedOut } }
        if kind == "quota" { fixture.connectError = .notAllowed(429) }
        if kind == "codex" { fixture.access = { throw CodexAccessError.unresponsive } }
        let validAccess = VoiceFlowFixture(app.services).access
        fixture.start()
        try await eventually("显示连接失败") { !fixture.call.isLive && fixture.call.phase.isFailure }
        try await eventually("详情说出原因") { try fixture.details().issues.contains { $0.id == .connection } }
        let recovery = try fixture.details().issues.first { $0.id == .connection }?.recovery
        let expected: [String: VoiceAction] = ["permission": .microphoneSettings, "codex": .start, "login": .useSystemVoice, "quota": .useSystemVoice]
        #expect(recovery == expected[kind], "登录与额度要先在 Mac 上处理，重拨没用，给换系统语音的钮")
        let said = try fixture.details().issues.map { String(localized: $0.message) }
        if kind == "codex" { #expect(said.contains("Codex 没响应，看看 Mac 上的提示")) }
        fixture.media.denied = false
        fixture.connectError = nil
        fixture.access = validAccess
        try await fixture.connect()
        try await fixture.hangUp()
    }

    @Test func 等凭证时挂断不等待网络_不会随后自己接通() async throws {
        let (app, fixture) = try await setup()
        defer { withExtendedLifetime(app) {} }
        let gate = AsyncStream<Void>.makeStream()
        fixture.access = {
            for await _ in gate.stream { break }
            throw CancellationError()
        }
        fixture.start()
        try await fixture.hangUp()
        gate.continuation.finish()
        #expect(fixture.controls.isEmpty)
        try await eventually("界面已挂断") { try fixture.details().activity == .ended }
        #expect(try fixture.details().issues.isEmpty)
    }

    @Test(arguments: ["ready", "connecting", "failure"])
    func 关闭完成前不呈现终态_释放后可重连且忽略旧事件(kind: String) async throws {
        let (app, fixture) = try await setup()
        let gate = AsyncStream<Void>.makeStream(), accessGate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish(); accessGate.continuation.finish() }
        let access = fixture.access
        if kind == "connecting" {
            fixture.access = {
                for await _ in accessGate.stream {}
                return try await access()
            }
            fixture.start()
            try await eventually("等待连接") { fixture.call.phase == .connecting }
        } else {
            try await fixture.connect()
            let request = try await fixture.handoff("整理发布清单")
            try await finish(app.services.store, "清单已整理", requests: [request])
            try await eventually("真实结果可见") { fixture.voiceRecord.replies.count == 1 }
        }
        let oldEvent = fixture.received
        fixture.media.closeGate = gate.stream
        if kind == "failure" { oldEvent?(.success(.failed(.server("连接已中断")))) }
        else { fixture.call.hangUp() }
        try await eventually("关闭停在设备边界") { fixture.media.closing }
        #expect(fixture.call.isLive)
        #expect(try fixture.details().active)
        let requests = fixture.voiceRecord.requests.count
        oldEvent?(.success(.delegation(.init(id: "late", turn: nil, text: "挂断前刚说的那句"))))
        oldEvent?(.success(.started))
        gate.continuation.finish()
        try await eventually("关闭真正完成") { !fixture.call.isLive }
        #expect(fixture.call.phase.isFailure == (kind == "failure"))
        #expect(fixture.voiceRecord.requests.count == requests + (kind == "connecting" ? 0 : 1), "关的时候才交到的，是挂断前说的，照样给 Cue")
        if kind != "connecting" { #expect(fixture.voiceRecord.replies.first?.text == "清单已整理") }
        fixture.media.closeGate = nil
        fixture.access = access
        accessGate.continuation.finish()
        try await fixture.connect()
        oldEvent?(.success(.failed(.server("旧连接迟到错误"))))
        oldEvent?(.success(.delegation(.init(id: "late-after-reconnect", turn: nil, text: "旧连接迟到请求"))))
        fixture.received?(.success(.usage(audioMs: 9876)))
        try await eventually("新连接已消费旧事件之后的屏障") { fixture.call.audioMs == 9876 || fixture.call.phase.isFailure }
        #expect(fixture.call.phase == .listening)
        #expect(fixture.voiceRecord.requests.isEmpty, "旧连接迟到的请求不进新的一通")
        try await fixture.hangUp()
    }
}
#endif
