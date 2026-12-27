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

    enum Meanwhile: CaseIterable { case resting, workingForCue, compactingForYou }

    /// 话、命令交出去了，这边没等到回应就不等了（超时、被取消），它照样会办：不管那会儿它在做什么，从交出那一刻起都是他的，Cue 插不进来
    /// （曾算回 Cue 的：Cue 接着说的排在他的后面，一轮到就把他的停了）
    @Test(arguments: Meanwhile.allCases) func whatItHasNotAnsweredYetIsAlreadyYours(_ meanwhile: Meanwhile) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-unanswered"), pid = try #require(rig.bridge.session(id: id)).pid, earlier = rig.fake.gate(), busy = rig.fake.gate(), yours = UUID()
            defer { for gate in [earlier, busy] { gate.openForever() }; _ = kill(pid, SIGCONT) }
            func cue(_ text: String) -> SessionMessage { SessionMessage(text: text, deliveryID: UUID().uuidString, policy: .cue) }
            func cutsIn() async { await #expect(throws: BridgeError.rejected(.userTurn)) { try await rig.bridge.send(cue("CUE-CUTS-IN"), to: id) } }
            rig.fake.on("CUE-FIRST", meanwhile == .workingForCue ? .held(earlier, then: .say("LATE")) : .say("CUE-DONE"))
            rig.onCompaction(.held(earlier, then: .say("SUMMARY")))
            rig.fake.on("YOUR-WORK", .held(busy, then: .say("DONE-FOR-YOU")))
            try await rig.bridge.send(cue("CUE-FIRST " + String(repeating: "填充 ", count: 800)), to: id)
            if meanwhile != .workingForCue { try await rig.settled(id, replying: "CUE-DONE") }
            if meanwhile == .compactingForYou { try await rig.bridge.command("/compact", opener: TurnOpener(delivery: UUID(), cue: false), in: id) }
            if meanwhile != .resting { try await earlier.reached() }

            try #require(kill(pid, SIGSTOP) == 0)
            let saying = Task {
                if meanwhile == .compactingForYou { return try await rig.bridge.command("/plan YOUR-WORK", opener: TurnOpener(delivery: yours, cue: false), in: id) }
                try await rig.bridge.send(SessionMessage(text: "YOUR-WORK", deliveryID: yours.uuidString), to: id)
            }
            await quietPeriod(.milliseconds(150))
            saying.cancel()
            await #expect(throws: CancellationError.self) { try await saying.value }
            await cutsIn()
            try #require(kill(pid, SIGCONT) == 0)
            try await busy.reached()
            try await eventually("算他开的") { rig.bridge.session(id: id)?.turnOpener?.delivery == yours }
            await cutsIn()
            busy.openForever()
            try await rig.settled(id, replying: "DONE-FOR-YOU")
            #expect(!rig.asks.contains { String(decoding: $0.body, as: UTF8.self).contains("CUE-CUTS-IN") })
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
            let messages = try rig.messages(session)
            #expect(messages.filter { $0.role == .known(.user) }.map(\.deliveryID).first == (speaks ? delivery : nil))
            #expect(!messages.contains { $0.text == ChatNotice.stopped.rawValue }, "他没按停止，它也什么都还没做")
        }
    }

    enum Unread: CaseIterable { case failed, stopped, left, killed }

    /// 上下文快满时换了模型再说一句：dsh 先压缩，压完才读它。没压成就出错、压到一半他按了停止、进程退了、被杀了，这句都在对话里，图与投送 id 都带着，
    /// 接着说它就看得到（曾只留在收件箱里，闲置回收时整句没了，CuePad 还显示已送达）
    @Test(arguments: Unread.allCases) func whatItNeverGotToReadIsInTheConversation(_ how: Unread) async throws {
        try await withDshRig { rig in
            // 他在 dsh 里可以改多满算快满：改小，不用真塞满一百万
            try FileManager.default.createDirectory(at: rig.root.appending(path: "dsh"), withIntermediateDirectories: true)
            try Data("- { id: compaction-basic, config: { thresholdRatio: 0.06, retainRatio: 0.001 } }\n".utf8).write(to: rig.root.appending(path: "dsh/cordis.patch.yml"))
            var id = try await rig.runtime.open(in: rig.work, launchToken: "token-full", name: nil, model: ModelKey(provider: "deepseek-official", id: "deepseek-v4-pro"), thinking: nil)
            let session = try #require(rig.bridge.session(id: id)), summary = rig.fake.gate(), delivery = UUID()
            defer { summary.openForever() }
            @MainActor func delivered() throws -> [String] { try rig.messages(session).filter { $0.deliveryID == delivery }.map(\.text) }
            rig.fake.on("A-LONG-READ", .say(String(repeating: "READ-IT ", count: 2_000)))
            rig.onCompaction(how == .failed ? .fail("no summary today", status: 400) : .held(summary, then: .say("LATE")))
            try await rig.say("A-LONG-READ " + String(repeating: "payload ", count: 40_000), to: id)
            try await rig.settled(id, replying: "READ-IT")
            try await rig.bridge.configure(SessionConfig(model: rig.model), in: id)
            try await rig.bridge.send(SessionMessage(text: "LOOK-AT-THIS", images: [MessageImage(mimeType: "image/png", data: redPNG)], deliveryID: delivery.uuidString), to: id)
            if how == .failed {
                try await eventually("没压成，报的是原因") { rig.bridge.session(id: id)?.errorMessage?.contains("no summary today") == true }
            } else { try await summary.reached() }
            if how == .stopped { try await rig.bridge.abort(id) }
            if how == .failed || how == .stopped {
                try await eventually("歇下时就在对话里了") { try delivered().count == 1 }
                let shown = try History.index(file: try #require(session.sessionFile), agent: .dsh, from: nil, files: scratchFiles)
                #expect(shown.messages.last?.deliveryID == delivery && shown.recap.lastReply == "" && shown.recap.pendingPrompt == nil, "排在最后，没有回答：\(shown.recap)")
            }

            if how == .killed { try #require(kill(session.pid, SIGKILL) == 0) } else { try await rig.bridge.end(id) }
            try await eventually("进程退了") { kill(session.pid, 0) != 0 && rig.bridge.session(id: id) == nil }
            id = try await rig.runtime.resume(IndexedSession(id: session.sessionID, path: try #require(session.sessionFile).path, cwd: rig.work.path, lastActivityAt: .now, agent: .dsh))
            try await eventually("重开时在对话里") { try delivered().count == 1 }
            rig.onCompaction(.say("SUMMARY"))
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let asked = try #require(rig.asks.last { !DshRig.compacts($0) })
            #expect(asked.prompt.contains(/LOOK-AT-THIS[\s\S]*GO-ON/) && asked.images.count == 1, "\(asked.prompt.prefix(300)) \(asked.images.count)")
            #expect(try delivered().count == 1 && delivered().first?.contains("![](cuepad://file/") == true)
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
