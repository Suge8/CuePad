#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// 托管会话的开工、说话、歇下在 `RealCueStartTests`，这里是 dsh 才有的。真 dsh（钉住的版本）连本用例的假模型。
/// dsh 的 ACP 实测不发 `session/request_permission`（0.2.1-rc.5：bash 在工作目录里、write 写到工作目录外，都直接执行）；它的提问与接着会话同各家（`RealHostedTurnTests`、`RealHostedResumeTests`）。
@MainActor
@Suite(RealAgents.needs(.dsh), RealAgents.tiered, .timeLimit(.minutes(3)))
struct RealDshTests {
    @Test func aMessageReachesTheModelAndItsAnswerComesBack() async throws {
        try await withDshRig { rig in
            let id = try await rig.runtime.open(in: rig.work, launchToken: "token-send", name: nil, model: rig.model, thinking: nil)
            let command = commandLine(of: try #require(rig.bridge.session(id: id)).pid)
            #expect(command.contains("/\(PinnedAgent.dsh.name)/\(PinnedAgent.dsh.version)/"), "起的不是钉住的 dsh：\(command)")
            let delivery = UUID(), image = MessageImage(mimeType: "image/png", data: redPNG)
            try await rig.bridge.send(SessionMessage(text: "Reply with exactly the word PONG.", images: [image], deliveryID: delivery.uuidString), to: id)
            try await rig.settled(id, replying: "PONG")
            let request = try #require(rig.fake.requests.first { $0.prompt.contains("PONG") }, "假模型没收到")
            #expect(request.api == .messages && request.model == rig.model.id && !request.tools.isEmpty, "\(request.api) \(request.model)")
            #expect(request.images.count == 1, "\(request.images)")
            let mine = try rig.messages(try #require(rig.bridge.session(id: id))).filter { $0.role == .known(.user) }
            #expect(mine.map(\.deliveryID) == [delivery] && mine.first?.text.contains("![](cuepad://file/") == true, "对话里带着图，认得出是哪次投送的：\(mine)")

            // 开场话以命令开头：照办，它替他说的那句也认得出；没替他说话的命令不占下一句的（曾被 /goal、/plan off 占去）
            let opening = UUID(), after = UUID()
            for (line, delivery, reply) in [("/plan Reply with exactly the word PLANNED.", opening, "PLANNED"), ("/plan off", UUID(), "PLANNED"), ("Reply with exactly the word AFTER.", after, "AFTER")] {
                try await rig.bridge.send(SessionMessage(text: line, deliveryID: delivery.uuidString), to: id)
                try await rig.settled(id, replying: reply)
            }
            #expect(try rig.messages(try #require(rig.bridge.session(id: id))).filter { $0.role == .known(.user) }.map(\.deliveryID) == [delivery, opening, after])
        }
    }

    @Test func stoppingAHeldRoundDisconnectsTheModelAndTheNextMessageIsAnswered() async throws {
        try await withDshRig { rig in
            let gate = rig.fake.gate()
            // 停下的那句没有回答，随后的话 dsh 与它并成同一条你的话（含“Take your time”）发给模型：只停第一次
            rig.fake.on("Take your time", times: 1, .held(gate, then: .say("LATE")))
            let id = try await rig.runtime.open(in: rig.work, launchToken: "token-stop", name: nil, model: rig.model, thinking: nil)
            try await rig.bridge.send(SessionMessage(text: "Take your time"), to: id)
            try await gate.reached()
            #expect(rig.bridge.session(id: id)?.state.isWorking == true)

            try await rig.bridge.abort(id)
            try await eventually("到模型的连接断了") { gate.waiting == 0 }
            try await eventually("会话歇下") { rig.bridge.session(id: id)?.state == .settled }

            try await rig.bridge.send(SessionMessage(text: "Reply with exactly the word NEXT."), to: id)
            try await rig.settled(id, replying: "NEXT")
            #expect(rig.bridge.session(id: id).map { rig.replies($0) }?.contains { $0.contains("LATE") } == false, "停下的那一轮不该有回答")
        }
    }

    /// 斜杠命令由随包插件执行。清单紧跟着开会话的回应发来，早先赶在 CuePad 认领会话之前就丢了：上下文快满时按“现在压缩”报没有这个命令
    @Test func aCommandOpensTheTurnOnlyWhenItPutsAModelToWork_AndSaysWhyItFailed() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-commands")
            #expect(Set(["compact", "goal", "plan", "permission"]).isSubset(of: rig.bridge.session(id: id)?.commands.map(\.name) ?? []))
            var last: TurnOpener?
            for (line, opens) in [("/compact", false), ("/plan off", false), ("/plan Reply with exactly the word PLANNED.", true), ("/plan off", false)] {
                let opener = TurnOpener(delivery: UUID(), cue: false)
                try await rig.bridge.command(line, opener: opener, in: id)
                try await eventually("\(line) 办完歇下") { rig.bridge.session(id: id)?.state == .settled }
                if opens { last = opener }
                #expect(rig.bridge.session(id: id)?.turnOpener == last, "\(line)")
            }
            #expect(rig.bridge.session(id: id).map { rig.replies($0) }?.last?.contains("PLANNED") == true, "歇下时 /plan 带的那句已经答完")

            rig.fake.on("BREAK-IT", .fail("the key is out of money"))
            for (line, reason) in [("/permission nope", "unknown preset \"nope\""), ("/plan BREAK-IT", "the key is out of money")] {
                try await rig.bridge.command(line, in: id)
                try await eventually("\(line) 没做成，说的是原话") { rig.bridge.session(id: id)?.errorMessage?.contains(reason) == true }
            }
        }
    }

    /// /goal 一轮接一轮地自己做：都算它那一轮，两轮之间不歇下、不响“做完了”。做成了歇下，做不下去报原因，中间他说了话就停下目标、只答这句
    @Test func aGoalIsOneTurnUntilItIsMetOrBlockedOrYouSpeak() async throws {
        try await withDshRig { rig in
            /// 前两轮只说还没好，第三轮读了目标的编号再标成 `outcome`，随后 dsh 让它说句收尾的话
            func resolve(_ objective: String, as outcome: [String: any Sendable], closing: String, second: FakeReply = .say("still going")) {
                rig.fake.on(objective) { request in
                    if !request.prompt.contains("<goal_round>") { return .say(closing) }
                    if request.prompt.contains("Round: 2/") { return second }
                    guard request.prompt.contains("Round: 3/") else { return .say("still going") }
                    guard let read = request.results.last else { return .call("get_goal", [:]) }
                    let goal = ((try? JSONSerialization.jsonObject(with: Data(read.utf8))) as? [String: Any])?["goal"] as? [String: Any]
                    return .call("update_goal", outcome.merging(["goal_id": goal?["id"] as? String ?? "", "revision": goal?["revision"] as? Int ?? 0]) { $1 })
                }
            }
            func rounds(_ objective: String) -> Int { rig.fake.requests.count { $0.prompt.contains("<goal_round>") && $0.prompt.contains(objective) } }
            let id = try await rig.open("token-goal")

            resolve("MEET-IT", as: ["action": "complete"], closing: "MET")
            let log = ChangeLog(rig.bridge), goal = TurnOpener(delivery: UUID(), cue: false)
            try await rig.bridge.command("/goal MEET-IT", opener: goal, in: id)
            try await rig.settled(id, replying: "MET")
            try await eventually("记下歇过了") { log.settles > 0 }
            #expect(log.settles == 1 && rig.bridge.session(id: id)?.turnOpener == goal && rounds("MEET-IT") > 3, "\(log.states)")

            // 长活里模型自己建目标（dsh 的工具说明叫它这么做），他只说了一句普通的话
            let second = rig.fake.gate()
            defer { second.openForever() }
            resolve("KEEP-AT-IT", as: ["action": "complete"], closing: "ALL-DONE", second: .held(second, then: .say("still going")))
            rig.fake.on("A-LONG-JOB", times: 1, .call("create_goal", ["objective": "KEEP-AT-IT"]))
            try await rig.bridge.send(SessionMessage(text: "A-LONG-JOB"), to: id)
            try await second.reached()
            #expect(rig.bridge.session(id: id)?.state.isWorking == true)
            second.openForever()
            try await rig.settled(id, replying: "ALL-DONE")
            try await eventually("记下歇过了") { log.settles > 1 }
            #expect(log.settles == 2 && rounds("KEEP-AT-IT") > 3, "\(log.states)")

            resolve("NEEDS-A-KEY", as: ["action": "blocked", "blocked_reason": "no key for the registry"], closing: "BLOCKED")
            try await rig.bridge.command("/goal NEEDS-A-KEY", in: id)
            try await eventually("做不下去，报的是它说的原因") { rig.bridge.session(id: id)?.errorMessage?.contains("no key for the registry") == true }
            try await rig.bridge.send(SessionMessage(text: "Reply with exactly the word SKIPPED."), to: id)
            try await rig.settled(id, replying: "SKIPPED")

            try await rig.bridge.command("/goal clear", in: id)
            try await eventually("清掉了") { rig.bridge.session(id: id)?.state == .settled }
            try await rig.bridge.command("/goal NEVER-MET", in: id)
            try await eventually("做了几轮") { rounds("NEVER-MET") > 3 }
            try await rig.bridge.send(SessionMessage(text: "Reply with exactly the word NEXT."), to: id)
            try await rig.settled(id, replying: "NEXT")
            let done = rounds("NEVER-MET")
            await quietPeriod(.seconds(1))
            #expect(rounds("NEVER-MET") == done && rig.bridge.session(id: id)?.state == .settled, "说了话，目标不再自己接着做")
        }
    }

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
            await #expect(throws: CancellationError.self) { try await saying.value }
            await quietPeriod(.milliseconds(500))
            #expect(rig.bridge.session(id: id)?.state == .settled && log.settles == 1 && busy.waiting == 0, "\(log.states)")
            try await rig.bridge.send(SessionMessage(text: "AFTER-THAT"), to: id)
            try await rig.settled(id, replying: "AFTER-THAT")
            #expect(!rig.fake.requests.contains { String(decoding: $0.body, as: UTF8.self).contains("STOPPED-EARLY") })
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

    /// 后台命令做完，dsh 自己叫醒主会话接着干：没有谁开口，也显示在工作、停得住（曾一直显示歇着，停止按不了）
    @Test func wakingOnItsOwnIsATurnToo() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-wake")
            @MainActor func session() -> Session? { rig.bridge.session(id: id) }
            for stops in [false, true] {
                let woken = rig.fake.gate(), build = "BUILD-\(stops)"
                defer { woken.openForever() }
                let command: FakeReply = .call("bash", ["command": "until [ -e \(build) ]; do sleep 0.05; done", "description": build, "run_in_background": true])
                rig.fake.on("START-\(build)", command, .say("waiting for \(build)"))
                rig.fake.on("background job", .held(woken, then: .say("built \(build)")))
                try await rig.bridge.send(SessionMessage(text: "START-\(build)"), to: id)
                try await rig.settled(id, replying: "waiting for \(build)")
                try Data().write(to: rig.work.appending(path: build))
                try await woken.reached()
                try await eventually("显示在工作") { session()?.state.isWorking == true }
                if stops {
                    try await rig.bridge.abort(id)
                    #expect(woken.waiting == 0 && session()?.state == .settled)
                } else {
                    woken.openForever()
                    try await rig.settled(id, replying: "built \(build)")
                }
            }

            // 醒来问了一句，他没答、说了别的：旧的撤下，显示的是这一轮问的（曾一直挂着旧的，dsh 已经不等它了）
            func ask(_ question: String) -> FakeReply {
                let options = [["label": "Tea", "description": "hot"], ["label": "Coffee", "description": "strong"]]
                return .call("ask_user_question", ["questions": [["id": "drink", "question": question, "header": "Drink", "multi_select": false, "options": options] as [String: any Sendable]]])
            }
            rig.fake.on("START-ASKING", .call("bash", ["command": "true", "description": "quick", "run_in_background": true]), .say("waiting"))
            rig.fake.on("background job", ask("Which one now?"))
            rig.fake.on("SOMETHING-ELSE", ask("Which one instead?"))
            try await rig.say("START-ASKING", to: id)
            try await eventually("它醒来问了") { session()?.question?.text == "Which one now?" }
            try await rig.say("SOMETHING-ELSE", to: id)
            try await eventually("换成这一轮问的") { session()?.question?.text == "Which one instead?" }
            #expect(session()?.question?.behind == nil)
        }
    }
}
#endif
