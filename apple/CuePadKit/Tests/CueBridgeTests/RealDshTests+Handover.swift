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

    /// 它手上的命令还在收拾，他又说了一句、随即退出 CuePad：这句没轮到，说得清没有发出，不报已送达
    @Test func whatYouSayJustBeforeQuittingIsNotReportedAsDelivered() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-quitting")
            rig.fake.on("BUSY-WITH-THIS", rig.slow("main"))
            try await rig.say("BUSY-WITH-THIS", to: id)
            try await eventually("在跑") { rig.has("main-began") }
            let saying = Task { try await rig.say("TOO-LATE", to: id) }
            try await eventually("手上的命令在收拾") { rig.has("main-ending") }
            let quitting = Task { await rig.runtime.stop()() }
            await quietPeriod(.milliseconds(150))
            try rig.release("main")
            await #expect(throws: BridgeError.rejected(.stopped)) { try await saying.value }
            await quitting.value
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

    enum Unread: CaseIterable { case failed, stopped, quit, killed }

    /// 收下了、它还没读到，就出错、被停下、退出了 CuePad、被杀掉：这句都在对话里，图与投送 id 都带着，和下一句一起看（曾只留在收件箱里，闲置回收时
    /// 整句没了；曾还没落盘就报送达）。之后照样打得开（曾由插件补写进对话，新会话的第一句这样一补，dsh 就认定记录坏了，再也打不开）
    @Test(arguments: Unread.allCases, [true, false]) func whatItNeverGotToReadIsInTheConversation(_ how: Unread, _ opening: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let gate = rig.work.appending(path: "step-released"), broken = rig.work.appending(path: "step-fails")
            var id = try await rig.open("token-unread")
            let session = try #require(rig.bridge.session(id: id)), file = try #require(session.sessionFile), delivery = UUID()
            @MainActor func shown() throws -> HistoryUpdate { try History.index(file: file, agent: .dsh, from: nil, files: scratchFiles) }
            @MainActor func reopen() async throws {
                try await eventually("进程退了") { rig.bridge.session(id: id) == nil }
                id = try await rig.runtime.resume(IndexedSession(id: session.sessionID, path: file.path, cwd: rig.work.path, lastActivityAt: .now, agent: .dsh))
            }
            if !opening {
                try rig.release("step")
                try await rig.say("BEFORE", to: id)
                try await rig.settled(id, replying: "BEFORE")
                try FileManager.default.removeItem(at: gate)
            }
            try await rig.bridge.send(SessionMessage(text: "LOOK-AT-THIS", images: [MessageImage(mimeType: "image/png", data: redPNG)], deliveryID: delivery.uuidString), to: id)
            switch how {
            case .failed:
                try Data().write(to: broken)
                try await eventually("报的是原因") { rig.bridge.session(id: id)?.errorMessage?.contains("no luck today") == true }
                try FileManager.default.removeItem(at: broken)
                try await rig.bridge.end(id)
            case .stopped:
                try await rig.bridge.abort(id)
                try await rig.bridge.end(id)
            case .quit:
                await rig.runtime.stop()()
                try rig.runtime.start()
            case .killed: try #require(kill(session.pid, SIGKILL) == 0)
            }
            try await eventually("在对话里，排在最后") { try shown().messages.last?.deliveryID == delivery }
            #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count { $0.contains("agent/inbox/spliced") } < 20, "曾在退出时空转，几秒里写进几万条")
            try await reopen()
            if how != .killed { #expect(try shown().recap.lastReply == "" && shown().recap.pendingPrompt == nil, "没有回答，也不在等") }

            try rig.release("step")
            rig.fake.on("GO-ON", .say("GOING-ON"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GOING-ON")
            let asked = try #require(rig.asks.last)
            #expect(asked.prompt.contains(/LOOK-AT-THIS[\s\S]*GO-ON/) && asked.images.count == 1, "\(asked.prompt.prefix(300)) \(asked.images.count)")
            try await rig.bridge.end(id)
            try await reopen()
            try await rig.say("ONCE-MORE", to: id)
            try await rig.settled(id, replying: "ONCE-MORE")
            let said = try shown().messages.filter { $0.role == .known(.user) }
            #expect(said.count { $0.deliveryID == delivery && $0.text.contains("![](cuepad://file/") } == 1 && said.count == (opening ? 3 : 4), "\(said.map(\.text))")
        }
    }

    enum Rested: CaseIterable { case failed, stopped }

    /// 没读到就出错了的，他按个命令（多半是压缩）它就接着看；是他按停止的不看，等他下一句。歇久了睡过一觉都一样
    @Test(arguments: Rested.allCases, [false, true]) func aCommandPicksUpWhatItFailedToRead(_ how: Rested, _ slept: Bool) async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            var id = try await rig.open("token-picks-up")
            let session = try #require(rig.bridge.session(id: id)), broken = rig.work.appending(path: "step-fails")
            try await rig.say("NOT-READ-YET", to: id)
            if how == .stopped { try await rig.bridge.abort(id) } else {
                try Data().write(to: broken)
                try await eventually("出错了") { rig.bridge.session(id: id)?.errorMessage != nil }
                try FileManager.default.removeItem(at: broken)
            }
            if slept {
                try await rig.bridge.end(id)
                id = try await rig.runtime.resume(IndexedSession(id: session.sessionID, path: try #require(session.sessionFile).path, cwd: rig.work.path, lastActivityAt: .now, agent: .dsh))
                try await eventually("斜杠命令的清单到了") { rig.bridge.session(id: id)?.commands.isEmpty == false }
            }
            try rig.release("step")
            try await rig.say("/plan off", to: id)
            if how == .stopped {
                await quietPeriod(.milliseconds(300))
                #expect(rig.asks.isEmpty && rig.bridge.session(id: id)?.state == .settled)
                try await rig.say("GO-ON", to: id)
            }
            try await rig.settled(id, replying: how == .stopped ? "GO-ON" : "NOT-READ-YET")
            #expect(rig.asks.count == 1 && rig.asks.first?.prompt.contains("NOT-READ-YET") == true)
        }
    }

    /// 按停止时它还没看到的：子代理交回的不要了，他说的那句留着，和下一句一起看。这中间后台命令做完把它叫醒，也不顺手把停掉的那句做起来
    @Test func whatYouStoppedWaitsForYourNextWords() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-waits"), child = rig.fake.gate()
            defer { child.openForever() }
            func body(_ request: FakeRequest?) -> String { String(decoding: request?.body ?? Data(), as: UTF8.self) }
            rig.fake.on("HAND-IT-OUT", .calls([
                .call("subagent", ["description": "Check", "prompt": "THE-CHILD"]),
                .call("bash", ["command": "until [ -e build-released ]; do sleep 0.02; done", "description": "build", "run_in_background": true]),
            ]), .say("waiting"))
            rig.fake.on("THE-CHILD", .held(child, then: .say("CHILD-REPORT")))
            try rig.release("step")
            try await rig.say("HAND-IT-OUT", to: id)
            try await eventually("说完了，在等子代理") { child.waiting == 1 && rig.bridge.session(id: id).map { rig.replies($0).last == "waiting" } == true }
            try FileManager.default.removeItem(at: rig.work.appending(path: "step-released"))
            child.openForever()
            try await eventually("子代理交回了") { try rig.recorded(id, ["CHILD-REPORT"]) }
            try await rig.say("NOT-READ-YET", to: id)
            try await rig.bridge.abort(id)

            let asked = rig.asks.count
            try rig.release("step")
            try rig.release("build")
            try await eventually("后台命令做完，它醒来看过了") { rig.asks.count == asked + 1 && rig.bridge.session(id: id)?.state == .settled }
            #expect(!body(rig.asks.last).contains("NOT-READ-YET"))
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")
            #expect(body(rig.asks.last).contains("NOT-READ-YET") && !body(rig.asks.last).contains("CHILD-REPORT"))
        }
    }

    /// 他自己装的插件不许它看的（查出密钥之类）：不给它看，也不一遍遍重交；下一句照答
    @Test func whatAPluginTurnsAwayStaysAway() async throws {
        try await withDshRig { rig in
            try rig.holdsEveryStep()
            let id = try await rig.open("token-vetoed"), vetoed = rig.work.appending(path: "step-vetoed"), log = ChangeLog(rig.bridge)
            try Data().write(to: vetoed)
            try await rig.say("TURNED-AWAY", to: id)
            try await eventually("歇下了") { log.settles == 1 }
            try FileManager.default.removeItem(at: vetoed)
            try rig.release("step")
            try await rig.say("GO-ON", to: id)
            try await rig.settled(id, replying: "GO-ON")
            #expect(rig.asks.count == 1 && rig.asks.first?.prompt.contains("TURNED-AWAY") == false)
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
