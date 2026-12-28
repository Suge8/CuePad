#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 交给 dsh 的话与命令：还没轮到就停下、又来一句、这边不等了、它收不下时，各怎么办。
extension RealDshTests {
    /// 刚说就停：它在跑、歇着都一样，还没读到，停止和这句一起到。都停住，至多歇下一次，这句报没交出（目标曾照跑到 256 轮；曾多响一次“做完了”），
    /// 也不跟着下一句再冒出来
    @Test(arguments: ["/goal STOPPED-EARLY", "STOPPED-EARLY"], [true, false]) func stoppingBeforeItBeganStopsIt(_ line: String, _ working: Bool) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-early"), pid = try #require(rig.bridge.session(id: id)).pid, busy = rig.fake.gate()
            rig.fake.on("BUSY-WITH-THIS", times: 1, .held(busy, then: .say("LATE")))
            if working {
                try await rig.say("BUSY-WITH-THIS", to: id)
                try await busy.reached()
            }
            let log = ChangeLog(rig.bridge)
            try #require(kill(pid, SIGSTOP) == 0)
            defer { _ = kill(pid, SIGCONT) }
            let saying = Task { try await rig.say(line, to: id) }, stopping = Task { try await rig.bridge.abort(id) }
            await quietPeriod(.milliseconds(150))
            try #require(kill(pid, SIGCONT) == 0)
            try await stopping.value
            await #expect(throws: BridgeError.rejected(.stopped)) { try await saying.value }
            await quietPeriod(.milliseconds(500))
            #expect(rig.bridge.session(id: id)?.state == .settled && log.settles == (working ? 1 : 0) && busy.waiting == 0, "\(log.states)")
            try await rig.bridge.send(SessionMessage(text: "AFTER-THAT"), to: id)
            try await rig.settled(id, replying: "AFTER-THAT")
            #expect(!rig.fake.requests.contains { String(decoding: $0.body, as: UTF8.self).contains("STOPPED-EARLY") })
        }
    }

    /// 它手上的命令还在收拾，他又说了一句、随即退出 CuePad：这句没轮到，说得清没有发出，不报已送达
    @Test func whatYouSayJustBeforeQuittingIsNotReportedAsDelivered() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-quitting")
            rig.fake.on("BUSY-WITH-THIS", rig.slow("main"))
            try await rig.say("BUSY-WITH-THIS", to: id)
            try await eventually("在跑") { rig.has("main-began") }
            let saying = Task { try await rig.say("TOO-LATE", to: id) }
            try await eventually("手上的命令在收拾") { rig.has("main-ending") }
            await #expect(throws: BridgeError.rejected(.noTurn), "有一句等着接手，提醒不插，随下一句带去") { try await rig.bridge.remind("TASK-CHANGED", in: id) }
            let quitting = Task { await rig.runtime.stop()() }
            await quietPeriod(.milliseconds(150))
            try rig.release("main")
            await #expect(throws: BridgeError.rejected(.stopped)) { try await saying.value }
            await quitting.value
        }
    }

    /// 派出的子代理还在干，他退出 CuePad：收场时子代理交回一句“被停下了”，也叫不醒谁，不再请求模型
    @Test func quittingAsksNothingMoreOfTheModel() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-quit-quietly")
            rig.fake.on("HAND-IT-OUT", .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]), .say("waiting"))
            rig.fake.on("THE-CHILD", rig.slow("child"))
            try await rig.say("HAND-IT-OUT", to: id)
            try await eventually("说完了，在等子代理") { rig.has("child-began") && rig.bridge.session(id: id).map { rig.replies($0).last == "waiting" } == true }
            let before = rig.asks.count, quitting = Task { await rig.runtime.stop()() }
            try await eventually("子代理在收拾") { rig.has("child-ending") }
            try rig.release("child")
            await quitting.value
            #expect(rig.asks.count == before)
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
            try await rig.bridge.send(cue("CUE-AFTERWARDS"), to: id)
            try await rig.settled(id, replying: "CUE-AFTERWARDS")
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

    /// 它要一口气跑几条命令，头一条还在跑，他就说了下一句：没跑成的那几条算上一轮的，不显示成这一轮在做的
    @Test func whatItLeftUndoneIsNotShownAsTheNextRound() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-undone"), yours = UUID(), log = ChangeLog(rig.bridge)
            rig.fake.on("START", .calls((0..<6).map { rig.slow("job\($0)") }), .say("LATE"))
            try await rig.say("START", to: id)
            try await eventually("头一条在跑") { rig.has("job0-began") }
            let saying = Task { try await rig.bridge.send(SessionMessage(text: "AND-THIS", deliveryID: yours.uuidString), to: id) }
            try await eventually("在收拾") { rig.has("job0-ending") }
            try rig.release("job0")
            try await saying.value
            try await rig.settled(id, replying: "AND-THIS")
            try await eventually("歇下了") { log.settles == 1 }
            let details = log.changes.compactMap { change -> String? in
                guard case .stateChanged(let session, _) = change, session.turnOpener?.delivery == yours else { return nil }
                return session.detail
            }
            #expect(details == [])
        }
    }

    /// 开始办了，会话记录却写不进去（磁盘满、文件写不了）：不报已送达，说得出原因。曾报送达，进程一退这句就没了
    @Test func whatItCannotWriteDownIsNotReportedAsDelivered() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-unwritable")
            try await rig.say("BEFORE", to: id)
            try await rig.settled(id, replying: "BEFORE")
            let file = try #require(rig.bridge.session(id: id)?.sessionFile).path
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file)
            do {
                try await rig.say("IMPORTANT", to: id)
                Issue.record("说成送达了")
            } catch BridgeError.operationStarted(let reason) { #expect(reason.text.contains("EACCES"), "\(reason.text)") }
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
