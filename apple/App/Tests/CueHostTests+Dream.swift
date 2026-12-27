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
        func hear(_ count: Range<Int>) async throws {
            try await rig.store.writeTranscript(SessionTranscript(sessionID: "chat", messages: count.map {
                ChatMessage(sessionID: "chat", entryID: "u\($0)", seq: Int64($0 + 1), role: .user, text: "别加没人要的测试（第 \($0) 处）", at: .now)
            }, recap: Recap()))
        }
        try await hear(0..<40)
        try await eventually("整理的那一次额度用完") { tries.withLock { $0 } == 1 }
        try await eventually("那一次停下") { rig.brainPIDs.count == 1 }
        try await hear(40..<80)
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
        func hear(_ count: Range<Int>) async throws {
            try await rig.store.writeTranscript(SessionTranscript(sessionID: "chat", messages: count.map {
                ChatMessage(sessionID: "chat", entryID: "u\($0)", seq: Int64($0 + 1), role: .user, text: "别加没人要的测试（第 \($0) 处）", at: .now)
            }, recap: Recap()))
        }
        try await hear(0..<40)
        try await eventually("那一批出错") { tries.withLock { $0 } == 1 }
        try await eventually("那一次停下") { rig.brainPIDs.count == 1 }
        try await hear(40..<280)
        try await rig.message(.cue, containing: "已记成重点")
        await rig.stop()
    }

    @Test func 一口气读进来几批话_接着听完_不等他再开口() async throws {
        let rig = try await Rig()
        try await rig.store.writeTranscript(SessionTranscript(sessionID: "chat", messages: (0..<240).map {
            ChatMessage(sessionID: "chat", entryID: "u\($0)", seq: Int64($0 + 1), role: .user, text: "看看第 \($0) 项", at: .now)
        }, recap: Recap()))
        try await eventually("最后那一批也听了") { rig.model.server.requests.contains { $0.prompt.contains("<said>") && $0.prompt.contains("第 239 项") } }
        await rig.stop()
    }
}
#endif
