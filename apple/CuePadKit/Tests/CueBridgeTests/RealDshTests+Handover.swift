#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 交给 dsh 的话与命令：它还没读到就停下、又来一句、这边不等了、它读不成时，各怎么办。
extension RealDshTests {
    /// 刚说就停：它还没读到，停止和这句一起到。都停住，只歇下一次，这句报没交出（目标曾照跑到 256 轮；曾多响一次“做完了”），也不跟着下一句再冒出来
    @Test(arguments: ["/goal STOPPED-EARLY", "STOPPED-EARLY"]) func stoppingBeforeItBeganStopsIt(_ line: String) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-early"), pid = try #require(rig.bridge.session(id: id)).pid, busy = rig.fake.gate()
            rig.fake.on("BUSY-WITH-THIS", times: 1, .held(busy, then: .say("LATE")))
            try await rig.say("BUSY-WITH-THIS", to: id)
            try await busy.reached()
            let log = ChangeLog(rig.bridge)
            try #require(kill(pid, SIGSTOP) == 0)
            defer { _ = kill(pid, SIGCONT) }
            let saying = Task { try await rig.say(line, to: id) }, stopping = Task { try await rig.bridge.abort(id) }
            await quietPeriod(.milliseconds(150))
            try #require(kill(pid, SIGCONT) == 0)
            try await stopping.value
            await #expect(throws: BridgeError.rejected(.stopped)) { try await saying.value }
            await quietPeriod(.milliseconds(500))
            #expect(rig.bridge.session(id: id)?.state == .settled && log.settles == 1 && busy.waiting == 0, "\(log.states)")
            try await rig.bridge.send(SessionMessage(text: "AFTER-THAT"), to: id)
            try await rig.settled(id, replying: "AFTER-THAT")
            #expect(!rig.fake.requests.contains { String(decoding: $0.body, as: UTF8.self).contains("STOPPED-EARLY") })
        }
    }

    /// 话交出去了，这边没等到回应就不等了（超时、被取消），它照样办：活是他的，Cue 打断不了（曾还算 Cue 的，下一句 Cue 的就把它停了）
    @Test func whatItTookUpAfterWeStoppedWaitingIsStillYours() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-late"), pid = try #require(rig.bridge.session(id: id)).pid, busy = rig.fake.gate(), yours = UUID()
            defer { busy.openForever(); _ = kill(pid, SIGCONT) }
            func cue(_ text: String) -> SessionMessage { SessionMessage(text: text, deliveryID: UUID().uuidString, policy: .cue) }
            try await rig.bridge.send(cue("CUE-FIRST"), to: id)
            try await rig.settled(id, replying: "CUE-FIRST")
            rig.fake.on("YOUR-WORK", .held(busy, then: .say("DONE-FOR-YOU")))
            try #require(kill(pid, SIGSTOP) == 0)
            let saying = Task { try await rig.bridge.send(SessionMessage(text: "YOUR-WORK", deliveryID: yours.uuidString), to: id) }
            await quietPeriod(.milliseconds(150))
            saying.cancel()
            await #expect(throws: CancellationError.self) { try await saying.value }
            try #require(kill(pid, SIGCONT) == 0)
            try await busy.reached()
            #expect(rig.bridge.session(id: id)?.turnOpener?.delivery == yours)
            await #expect(throws: BridgeError.rejected(.userTurn)) { try await rig.bridge.send(cue("CUE-CUTS-IN"), to: id) }
        }
    }

    /// 刚说的它还没读，他又按了命令，两样一起到：先的那样照样办到。先说话再压缩，压完照答，图和投送 id 都在（曾留在收件箱里，闲置回收时就丢了）；
    /// 先按带着话的命令再说话，两句一起看（命令曾整条丢掉）
    @Test(arguments: [("LOOK-AT-THIS", "/compact"), ("/plan LOOK-AT-THIS", "AND-THIS")]) func theFirstOfTwoSentTogetherIsNotLost(_ first: String, _ second: String) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-together"), pid = try #require(rig.bridge.session(id: id)).pid, delivery = UUID(), speaks = !first.hasPrefix("/")
            let message = SessionMessage(text: first, images: [MessageImage(mimeType: "image/png", data: redPNG)], deliveryID: delivery.uuidString)
            try #require(kill(pid, SIGSTOP) == 0)
            defer { _ = kill(pid, SIGCONT) }
            let saying = Task { if speaks { try await rig.bridge.send(message, to: id) } else { try await rig.say(first, to: id) } }
            let next = Task { try await rig.say(second, to: id) }
            await quietPeriod(.milliseconds(150))
            try #require(kill(pid, SIGCONT) == 0)
            try await saying.value
            try await next.value
            try await rig.settled(id, replying: "LOOK-AT-THIS")
            let session = try #require(rig.bridge.session(id: id)), asked = try #require(rig.fake.requests.first { $0.prompt.contains("LOOK-AT-THIS") })
            #expect(asked.images.count == (speaks ? 1 : 0) && asked.prompt.contains("AND-THIS") != speaks && session.errorMessage == nil, "\(asked.prompt)")
            #expect(try rig.messages(session).filter { $0.role == .known(.user) }.map(\.deliveryID).first == (speaks ? delivery : nil))
        }
    }

    /// 上下文快满时换了模型再说一句：dsh 要先压缩，没压成就出错，这句还没读。他按“现在压缩”，压完接着答（曾留到他再说无关的话才一起办）
    @Test func whatItCouldNotReadIsReadAfterYouCompact() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-full"), delivery = UUID()
            // dsh 按字数估，一百万的窗口要这么多才算快满
            rig.fake.on("A-LONG-READ", .say(String(repeating: "1234567890", count: 71_000)))
            rig.fake.on("CHECKPOINT COMPACTION", .fail("no summary today", status: 400))
            try await rig.say("A-LONG-READ " + String(repeating: "payload ", count: 400_000), to: id)
            try await rig.settled(id, replying: "1234567890")
            try await rig.bridge.configure(SessionConfig(model: ModelKey(provider: "deepseek-official", id: "deepseek-v4-pro")), in: id)
            try await rig.bridge.send(SessionMessage(text: "LOOK-AT-THIS", deliveryID: delivery.uuidString), to: id)
            try await eventually("没压成，报的是原因") { rig.bridge.session(id: id)?.errorMessage?.contains("no summary today") == true }
            rig.fake.on("CHECKPOINT COMPACTION", .say("SUMMARY"))
            try await rig.bridge.command("/compact", in: id)
            try await rig.settled(id, replying: "LOOK-AT-THIS")
            #expect(try rig.messages(try #require(rig.bridge.session(id: id))).filter { $0.deliveryID == delivery }.count == 1)
        }
    }

    /// 图存不进去（磁盘满、目录写不了）：这句没交出、说得出原因，在办的那一轮照旧。曾先把它打断，再说下一句时这句连图带话不声不响没了
    @Test func aPictureItCannotKeepIsRefused_TheRoundGoesOn() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-refused"), busy = rig.fake.gate()
            defer { busy.openForever() }
            let store = rig.root.appending(path: "dsh/attachments/v1")
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            try Data().write(to: store.appending(path: "objects"))
            rig.fake.on("BUSY-WITH-THIS", .held(busy, then: .say("STILL-DONE")))
            try await rig.say("BUSY-WITH-THIS", to: id)
            try await busy.reached()
            do {
                try await rig.bridge.send(SessionMessage(text: "LOOK-AT-THIS", images: [MessageImage(mimeType: "image/png", data: redPNG)]), to: id)
                Issue.record("说成交出了")
            } catch BridgeError.refused(let reason) { #expect(!reason.isEmpty) }
            busy.openForever()
            try await rig.settled(id, replying: "STILL-DONE")
        }
    }
}
#endif
