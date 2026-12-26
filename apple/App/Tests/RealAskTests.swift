#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

/// 真 Pi 冒烟：同一项目里两条托管的真 Pi 会话（假模型），各由他开一轮、各问对方一次。模型在 bash 里跑 App 包里的 `cuepad ask … --wait`：
/// 会话认的是 Pi 给命令带的环境变量与 Pi 进程，问出去的话由这台 Mac 的执行器交给对方，对方答完，发问的那条在同一轮里读到回答。
@Suite(.releasesLibraries, .pinnedPi, .timeLimit(.minutes(4)))
struct RealAskTests {
    @Test func 两条托管的Pi会话互问一次_各自在同一轮里读到对方的回答() async throws {
        let rig = try await HistoryRulesTests.Rig()
        defer { rig.shutdown() }
        let project = try await rig.store.createProject(name: "Work", color: "blue")
        try await rig.store.setDirectory(rig.cwd.path, for: project.id)
        let a = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-a", name: nil, model: nil, thinking: nil))).sessionID
        let b = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-b", name: nil, model: nil, thinking: nil))).sessionID
        for id in [a, b] {
            try await eventually("\(id) 进了这个项目") { try await rig.store.sessionState(id)?.projectID == project.id }
        }
        let cuepad = "'\(Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path)'"
        let library = "'\(rig.services.location.directory.path)'"
        func asks(_ peer: String, _ question: String, answer: String, on start: String) {
            rig.model.on(start) { request in
                request.step == 0
                    ? .call("bash", ["command": "CUEPAD_LIBRARY_DIR=\(library) \(cuepad) ask \(peer) \(question) --wait 120 --json"])
                    : .say(request.results.last ?? "NO RESULT")
            }
            rig.model.on(question, .say(answer))
        }
        asks(b, "PEER-QUESTION-1", answer: "PEER-ANSWER-1", on: "ASK-B")
        asks(a, "PEER-QUESTION-2", answer: "PEER-ANSWER-2", on: "ASK-A")

        for (asker, peer, start, question, answer) in [(a, b, "ASK-B", "PEER-QUESTION-1", "PEER-ANSWER-1"), (b, a, "ASK-A", "PEER-QUESTION-2", "PEER-ANSWER-2")] {
            Workspace(services: rig.services).send(start, to: AgentTarget(session: asker))
            let result = try await askOutput(rig, start)
            let read = try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any], "\(result)")
            #expect(read["status"] as? String == "answered" && read["reply"] as? String == answer && read["session"] as? String == peer, "\(read)")
            let asked = try #require(rig.model.requests.last { !$0.isTitle && $0.prompt.hasSuffix("\n\(question)") })
            let name = try #require(try await rig.store.sessionNames([asker])[asker])
            // 自动起的名可能在问出去之后才换上
            #expect([start, name].contains { asked.prompt.hasPrefix("［同伴的询问］会话「\($0)」") }, "交给对方的话前面说明是哪条会话问的：\(asked.prompt)")
            let said = try await rig.store.chatMessages(of: peer).filter { $0.role == .known(.user) }
            let origins = try await rig.store.deliveryOrigins(among: said.compactMap(\.deliveryID))
            #expect(said.last?.text == question && said.last?.origin(origins)?.asker == asker, "对话里是问的原话，标着谁问的")
            try await eventually("\(asker) 这一轮答完") { try await rig.store.sessionState(asker)?.state == .known(.settled) }
        }
    }

    /// 听到 `start` 的那一轮里 `cuepad ask` 答了什么：被拒的也当场交回，不等到超时。
    func askOutput(_ rig: HistoryRulesTests.Rig, _ start: String) async throws -> String {
        let answered = { rig.model.requests.last { $0.prompt.contains(start) && $0.step == 1 }?.results.last }
        try await eventually("听到 \(start) 的那一轮跑完了 cuepad ask") { answered() != nil }
        return try #require(answered())
    }

    /// 别的扩展在歇着的会话里开一轮，不经 CuePad：写 `<agent 目录>/wake-<会话>` 时开，里面写着怎么开：
    /// 自定义消息（同 FireCode 交回、定时提醒）或用户的话（`sendUserMessage`，落成一条不带投送的用户消息）。
    private static let wakeExtension = #"""
        import { existsSync, readFileSync, rmSync } from "node:fs";
        import { join } from "node:path";
        export default function (pi: any) {
            pi.on("session_start", (_event: unknown, ctx: any) => {
                const path = join(process.env.PI_CODING_AGENT_DIR!, `wake-${ctx.sessionManager.getSessionId()}`);
                const tick = setInterval(() => {
                    if (!existsSync(path)) return;
                    const how = readFileSync(path, "utf8");
                    rmSync(path);
                    const text = "WAKE: the background job finished";
                    if (how === "user") pi.sendUserMessage(text);
                    else pi.sendMessage({ customType: "test-wake", content: text, display: true }, { triggerTurn: true });
                }, 10);
                tick.unref();
            });
        }
        """#

    /// 同伴问出的一轮真的歇下之后，别的扩展在这条会话里自己开一轮：库把它还给问之前那位（他那句，原来的轮号），照常推、算新回复。
    /// 桥手里仍是同伴那句（扩展不知道还了），归还只在库里认（`CueStore.turnOwner`）。
    @Test(arguments: ["custom", "user"])
    func 同伴问出的一轮歇下之后_别的扩展开的一轮回到他那句_推且算新回复(how: String) async throws {
        let rig = try await HistoryRulesTests.Rig()
        defer { rig.shutdown() }
        let wake = rig.agentDirectory.appending(path: "extensions/test-wake")
        try FileManager.default.createDirectory(at: wake, withIntermediateDirectories: true)
        try Data(Self.wakeExtension.utf8).write(to: wake.appending(path: "index.ts"))
        let project = try await rig.store.createProject(name: "Work", color: "blue")
        try await rig.store.setDirectory(rig.cwd.path, for: project.id)
        let a = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-a", name: nil, model: nil, thinking: nil))).sessionID
        let b = try #require(rig.bridge.session(id: try await rig.host.open(in: rig.cwd, launchToken: "ask-b", name: nil, model: nil, thinking: nil))).sessionID
        for id in [a, b] {
            try await eventually("\(id) 进了这个项目") { try await rig.store.sessionState(id)?.projectID == project.id }
        }
        let cuepad = "'\(Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad").path)'"
        let library = "'\(rig.services.location.directory.path)'"
        rig.model.on("HELLO-B", .say("HI-B"))
        rig.model.on("ASK-B") { request in
            request.step == 0
                ? .call("bash", ["command": "CUEPAD_LIBRARY_DIR=\(library) \(cuepad) ask \(b) PEER-QUESTION --wait 120 --json"])
                : .say(request.results.last ?? "NO RESULT")
        }
        rig.model.on("PEER-QUESTION", .say("PEER-ANSWER"))
        rig.model.on("WAKE:", .say("WOKE-DONE"))

        Workspace(services: rig.services).send("HELLO-B", to: AgentTarget(session: b))
        let mine = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "HI-B" && $0?.answered == true
        }?.turnOpener)
        Workspace(services: rig.services).send("ASK-B", to: AgentTarget(session: a))
        let read = try await askOutput(rig, "ASK-B")
        #expect(read.contains("PEER-ANSWER"), "a 没读到 b 的回答：\(read)")
        let asked = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "PEER-ANSWER" && $0?.answered == true
        })
        #expect(asked.askedBy == a && asked.notify == nil, "同伴问出的一轮歇下：\(String(describing: asked.askedBy)) \(String(describing: asked.notify))")

        try await rig.store.mark(.sessionSeen(b))
        #expect(!asked.isUnread(try await rig.store.sessionMarks()[b], at: .now), "看过之后同伴那一段不算新回复")

        try Data(how.utf8).write(to: rig.agentDirectory.appending(path: "wake-\(b)"), options: .atomic)
        let woke = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "WOKE-DONE" && $0?.answered == true
                && ($0?.turnStartedAt ?? .distantPast) > (asked.turnStartedAt ?? .distantPast)
        })
        #expect(woke.turnOpener == mine && woke.askedBy == nil, "别的扩展开的一轮：\(String(describing: woke.turnOpener))，问之前是 \(mine)")
        #expect(woke.notify != nil, "这一轮做完了不推")
        #expect(woke.isUnread(try await rig.store.sessionMarks()[b], at: .now), "这一轮的回复不算新回复")
        let question = try #require(rig.bridge.sessions.first { $0.sessionID == b }?.turnOpener?.delivery)
        #expect(question != mine.delivery, "桥手里仍是同伴那句")
        try await eventually("b 这一轮的回答读进对话") { try await rig.replies(of: b).last == "WOKE-DONE" }
        let reply = try await rig.store.askReply(question)
        #expect(reply.stage == .answered && reply.reply == "PEER-ANSWER", "发问方再读回答连着了还回去之后那一轮：\(reply)")
    }
}
#endif
