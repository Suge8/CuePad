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
            try await rig.bridge.send(SessionMessage(text: "Reply with exactly the word PONG."), to: id)
            try await rig.settled(id, replying: "PONG")
            let request = try #require(rig.fake.requests.first { $0.prompt.contains("PONG") }, "假模型没收到")
            #expect(request.api == .messages && request.model == rig.model.id && !request.tools.isEmpty, "\(request.api) \(request.model)")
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

    /// 刚交出就停：停止和这句话一起读进来，也停得住（目标曾照跑到 256 轮）
    @Test(arguments: ["/goal STOPPED-EARLY", "STOPPED-EARLY"]) func stoppingBeforeItBeganStopsIt(_ line: String) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-early"), pid = try #require(rig.bridge.session(id: id)).pid
            try #require(kill(pid, SIGSTOP) == 0)
            defer { _ = kill(pid, SIGCONT) }
            try await rig.say(line, to: id)
            let stopping = Task { try await rig.bridge.abort(id) }
            await quietPeriod(.milliseconds(150))
            try #require(kill(pid, SIGCONT) == 0)
            try await stopping.value
            await quietPeriod(.milliseconds(500))
            #expect(!rig.fake.requests.contains { $0.prompt.contains("STOPPED-EARLY") } && rig.bridge.session(id: id)?.state == .settled)
        }
    }

    /// 它在等派出的子代理时：说一句先答这句，子代理接着干；停止连子代理一起停（曾照跑，做完叫醒主会话接着干，而会话显示已停）
    @Test(arguments: ["/goal HAND-IT-OUT", "/plan HAND-IT-OUT", "HAND-IT-OUT"]) func speakingLeavesItsAgentsWorking_StoppingStopsThemToo(_ line: String) async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-agents"), children = rig.fake.gate()
            defer { children.openForever() }
            @MainActor func session() -> Session? { rig.bridge.session(id: id) }
            rig.fake.on("HAND-IT-OUT", times: 1, .calls((1...3).map { .call("subagent", ["description": "Check", "prompt": "CHILD-\($0)"]) }))
            rig.fake.on("CHILD-", .held(children, then: .say("child done")))
            // 收子代理时 dsh 给主会话留的话：模型听到就会又派一个
            rig.fake.on("was stopped before it finished", .call("subagent", ["description": "Retry", "prompt": "RETRY"]))
            let log = ChangeLog(rig.bridge)
            try await rig.say(line, to: id)
            try await eventually("主会话说完了，三个子代理都在干") { children.waiting == 3 && session().map { !rig.replies($0).isEmpty } == true }
            await quietPeriod(.milliseconds(300))
            #expect(session()?.state.isWorking == true && log.settles == 0, "还没做完：\(log.states)")

            let first = rig.fake.gate()
            defer { first.openForever() }
            rig.fake.on("MEANWHILE", times: 1, .held(first, then: .say("LATE")))
            try await rig.bridge.send(SessionMessage(text: "MEANWHILE"), to: id)
            try await first.reached()
            try await rig.bridge.send(SessionMessage(text: "AND-THIS"), to: id)
            try await eventually("先答了这句") { session().map { rig.replies($0).last?.contains("AND-THIS") } == true }
            #expect(children.waiting == 3 && session()?.state.isWorking == true)

            let asked = rig.fake.requests.count
            try await rig.bridge.abort(id)
            #expect(children.waiting == 0 && rig.fake.requests.count == asked && session()?.state == .settled, "停下报成时子代理都停了，没有谁再问过模型")
            let file = try #require(session()?.sessionFile)
            let said = try History.index(file: file, agent: .dsh, from: nil, files: scratchFiles).messages.map(\.text)
            #expect(said.count { $0 == ChatNotice.stopped.rawValue } == 1, "停下的只有被插话的那一轮，按停止时主会话歇着：\(said)")

            rig.fake.on("SEND-ANOTHER", times: 1, .call("subagent", ["description": "Check", "prompt": "NEW-KID"]))
            rig.fake.on("NEW-KID", .say("KID-REPORT"))
            try await rig.bridge.send(SessionMessage(text: "SEND-ANOTHER"), to: id)
            try await rig.settled(id, replying: "KID-REPORT")
            #expect(!rig.fake.requests.contains { $0.prompt.contains("was stopped before it finished") || $0.prompt.contains("RETRY") }, "停下的话没混进下一句")
        }
    }

    /// 它手上的命令要收拾一会儿才停：他说了一句又改成停止，一个子代理恰好这时做完，都不让它接着干（曾又去请求模型，停止一直等着）；停完马上说的一句照常答
    @Test func whileItIsWindingDownNothingWakesItAgain() async throws {
        try await withDshRig { rig in
            let id = try await rig.open("token-winding-down"), quick = rig.fake.gate()
            defer { quick.openForever() }
            @MainActor func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: rig.work.appending(path: name).path) }
            func slow(_ name: String, _ seconds: Double) -> FakeReply {
                .call("bash", ["command": "trap 'sleep \(seconds); touch \(name)-ended; exit' TERM; touch \(name)-began; sleep 30 & wait", "description": name])
            }
            let children: [FakeReply] = ["QUICK-ONE", "LONG-ONE"].map { .call("subagent", ["description": "Check", "prompt": $0]) }
            rig.fake.on("HAND-IT-OUT", .calls(children), slow("main", 0.6))
            rig.fake.on("QUICK-ONE", .held(quick, then: .say("quick done")))
            rig.fake.on("LONG-ONE", slow("child", 1.2))
            try await rig.bridge.send(SessionMessage(text: "HAND-IT-OUT"), to: id)
            try await eventually("都在干") { quick.waiting == 1 && exists("main-began") && exists("child-began") }

            let asked = rig.fake.requests.count, speaking = Task { try await rig.bridge.send(SessionMessage(text: "CHANGED-MY-MIND"), to: id) }
            await quietPeriod(.milliseconds(60))
            quick.openForever()
            try await rig.bridge.abort(id)
            _ = await speaking.result
            #expect(exists("child-ended") && rig.fake.requests.count == asked && rig.bridge.session(id: id)?.state == .settled)
            try await rig.bridge.send(SessionMessage(text: "AFTER-THAT"), to: id)
            try await rig.settled(id, replying: "AFTER-THAT")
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
        }
    }
}

func commandLine(of pid: Int32) -> String {
    let ps = Process()
    ps.executableURL = URL(filePath: "/bin/ps")
    ps.arguments = ["-p", String(pid), "-o", "command="]
    let output = Pipe()
    ps.standardOutput = output
    guard let exit = try? ProcessExit(launching: ps) else { return "" }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    _ = exit.blockingValue
    return text
}

@MainActor
final class DshRig {
    let root: URL
    let bridge: Bridge
    let fake: FakeModel
    let paths: AgentPaths
    let runtime: DshRuntime
    let model = ModelKey(provider: "deepseek-official", id: "deepseek-flash")
    var work: URL { root.appending(path: "work", directoryHint: .isDirectory) }

    static func environment(_ fake: FakeModel, in root: URL) throws -> [String: String] {
        try FileManager.default.createDirectory(at: root.appending(path: "home"), withIntermediateDirectories: true)
        return PinnedAgent.dsh.environment(home: root.appending(path: "home"), [
            "DSH_HOME": root.appending(path: "dsh").path, "DEEPSEEK_API_KEY": "fake-key", "DEEPSEEK_BASE_URL": fake.baseURL,
            "DEEPSEEK_SEARCH_BASE_URL": fake.baseURL, "DSH_TELEMETRY_DISABLED": "1",
        ])
    }

    init(fake: FakeModel? = nil) async throws {
        try PinnedAgent.dsh.require()
        root = try makeTempDirectory().resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root.appending(path: "work"), withIntermediateDirectories: true)
        let model: FakeModel
        if let fake { model = fake } else { model = try await FakeModel() }
        self.fake = model
        paths = AgentPaths(environment: try Self.environment(model, in: root))
        bridge = Bridge(socketDirectory: root.appending(path: "s", directoryHint: .isDirectory))
        runtime = DshRuntime(bridge: bridge, paths: paths, brief: SessionBrief(cuepad: PiProcess.cuepad), dsh: { PinnedAgent.dsh.executable }, locate: { PinnedAgent.dsh.locator }, timing: noDeadline)
        try bridge.start()
    }

    func stop() async {
        await runtime.stop()()
        bridge.stop()
        fake.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// 开好会话，斜杠命令的清单也到了
    func open(_ token: String) async throws -> Session.ID {
        let id = try await runtime.open(in: work, launchToken: token, name: nil, model: model, thinking: nil)
        try await eventually("斜杠命令的清单到了") { bridge.session(id: id)?.commands.isEmpty == false }
        return id
    }

    func say(_ line: String, to id: Session.ID) async throws {
        if line.hasPrefix("/") { try await bridge.command(line, in: id) } else { try await bridge.send(SessionMessage(text: line), to: id) }
    }

    func replies(_ session: Session) -> [String] {
        let file = session.sessionFile
        let messages = file.flatMap { try? History.index(file: $0, agent: .dsh, from: nil, files: scratchFiles).messages } ?? []
        return messages.filter { $0.role == .known(.pi) }.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func settled(_ id: Session.ID, replying text: String) async throws {
        try await eventually("这一轮做完，回答里有 \(text)") {
            self.bridge.session(id: id).map { $0.state == .settled && self.replies($0).last?.contains(text) == true } == true
        }
    }
}

@MainActor
func withDshRig(_ body: (DshRig) async throws -> Void) async throws {
    let rig = try await DshRig()
    do { try await body(rig) } catch { await rig.stop(); throw error }
    await rig.stop()
}
#endif
