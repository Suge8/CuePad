#if os(macOS)
import CueAgent
import CueBridge
@testable import CueStore
import CueTestSupport
import Darwin
import Foundation
import Synchronization
import Testing
@testable import CuePad

extension CueHostTests {
    @Test func 整理记忆那一次赶上额度用完_攒的话下次照样听() async throws {
        let rig = try await Rig()
        let tries = Mutex(0)
        rig.model.server.on({ $0.prompt.contains("<said>") }) { request in
            guard request.step == 0 else { return .say("") }
            return tries.withLock { $0 += 1; return $0 } == 1
                ? .fail("You have hit your usage limit.") : .call("keep", ["text": "你说过别加测试，已记成重点", "rule": "别加没人要的测试"])
        }
        try await Self.hear(0..<40, on: rig)
        try await eventually("整理的那一次额度用完") { tries.withLock { $0 } == 1 }
        try await eventually("那一次停下") { rig.brainPIDs.count == 1 }
        try await Self.hear(40..<80, on: rig)
        try await rig.message(.cue, containing: "已记成重点")
        #expect(rig.model.server.requests.last { $0.prompt.contains("<said>") }?.prompt.contains("第 0 处") == true)
        await rig.stop()
    }

    @Test func 整理记忆有一批回回出错_后面说的照样听到() async throws {
        let rig = try await Rig()
        let tries = Mutex(0)
        rig.model.server.on({ $0.prompt.contains("<said>") }) { request in
            guard request.step == 0 else { return .say("") }
            tries.withLock { $0 += 1 }
            return request.prompt.contains("第 3 处") ? .fail("Invalid request: the conversation could not be processed.") : .call("keep", ["text": "你说过别加测试，已记成重点", "rule": "别加没人要的测试"])
        }
        try await Self.hear(0..<40, on: rig)
        try await eventually("那一批出错") { tries.withLock { $0 } == 1 }
        try await eventually("那一次停下") { rig.brainPIDs.count == 1 }
        try await Self.hear(40..<280, on: rig)
        try await rig.message(.cue, containing: "已记成重点")
        await rig.stop()
    }

    @Test func 一口气读进来几批话_接着听完_不等他再开口() async throws {
        let rig = try await Rig()
        try await Self.hear(0..<240, on: rig)
        try await eventually("最后那一批也听了") { rig.model.server.requests.contains { $0.prompt.contains("<said>") && $0.prompt.contains("第 239 处") } }
        await rig.stop()
    }

    @Test func 还有一批等着听时停掉Cue_不再起大脑() async throws {
        let rig = try await Rig()
        let first = FakeGate()
        rig.model.server.on({ $0.prompt.contains("<said>") }) { _ in .held(first, then: .say("")) }
        try await Self.hear(0..<240, on: rig)
        try await first.reached()
        try await rig.say("请等我放行")
        try await eventually("值班的那一轮在忙") { rig.model.holding }
        first.open()
        try await eventually("第一批听完，下一批在等值班的那一轮") { rig.services.cue.keeper?.progress.heard == 200 && rig.brainPIDs.count == 1 }
        let launched = rig.launches.attempts
        await rig.services.cue.stop()()
        #expect(rig.launches.attempts == launched)
        await rig.stop()
    }

    private static func hear(_ count: Range<Int>, on rig: Rig) async throws {
        try await rig.store.writeTranscript(SessionTranscript(sessionID: "chat", messages: count.map {
            ChatMessage(sessionID: "chat", entryID: "u\($0)", seq: Int64($0 + 1), role: .user, text: "别加没人要的测试（第 \($0) 处）", at: .now)
        }, recap: Recap()))
    }
}
#endif
