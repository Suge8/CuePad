#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CuePad

extension RealAskTests {
    /// 别的扩展在歇着的会话里以用户的话开一轮（`sendUserMessage`，落成一条不带投送的用户消息，不经 CuePad）：写 `<agent 目录>/type-<会话>` 时开。
    static let typeExtension = #"""
        import { existsSync, rmSync } from "node:fs";
        import { join } from "node:path";
        export default function (pi: any) {
            pi.on("session_start", (_event: unknown, ctx: any) => {
                const path = join(process.env.PI_CODING_AGENT_DIR!, `type-${ctx.sessionManager.getSessionId()}`);
                const tick = setInterval(() => {
                    if (!existsSync(path)) return;
                    rmSync(path);
                    pi.sendUserMessage("TYPED: run the cleanup");
                }, 10);
                tick.unref();
            });
        }
        """#

    /// 删掉的"他在 Pi 里自己打一句"那条走的是用户角色的消息（不经 CuePad）：换成别的扩展以用户的话开一轮，
    /// 同伴那一段歇下之后这一轮还给他那句，照常推、算新回复。
    @Test func 审4_同伴问出的一轮歇下之后_别的扩展以用户的话开的一轮_回到他那句_推且算新回复() async throws {
        let rig = try await HistoryRulesTests.Rig()
        defer { rig.shutdown() }
        let typing = rig.agentDirectory.appending(path: "extensions/test-type")
        try FileManager.default.createDirectory(at: typing, withIntermediateDirectories: true)
        try Data(Self.typeExtension.utf8).write(to: typing.appending(path: "index.ts"))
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
        rig.model.on("TYPED:", .say("TYPED-DONE"))

        Workspace(services: rig.services).send("HELLO-B", to: AgentTarget(session: b))
        let mine = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "HI-B" && $0?.answered == true
        }?.turnOpener)
        Workspace(services: rig.services).send("ASK-B", to: AgentTarget(session: a))
        try await eventually("a 读到 b 的回答") { try await rig.replies(of: a).last?.contains("PEER-ANSWER") == true }
        let asked = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "PEER-ANSWER" && $0?.answered == true
        })
        try await rig.store.mark(.sessionSeen(b))
        #expect(!asked.isUnread(try await rig.store.sessionMarks()[b], at: .now), "看过之后同伴那一段不算新回复")

        try Data().write(to: rig.agentDirectory.appending(path: "type-\(b)"))
        let typed = try #require(try await eventually(rig.store, { try $0.sessionState(b) }) {
            $0?.state == .known(.settled) && $0?.lastReply == "TYPED-DONE" && $0?.answered == true
                && ($0?.turnStartedAt ?? .distantPast) > (asked.turnStartedAt ?? .distantPast)
        })
        #expect(typed.turnOpener == mine && typed.askedBy == nil, "别的扩展以用户的话开的一轮：\(String(describing: typed.turnOpener))，问之前是 \(mine)")
        #expect(typed.notify != nil, "这一轮做完了不推")
        #expect(typed.isUnread(try await rig.store.sessionMarks()[b], at: .now), "这一轮的回复不算新回复")
    }
}
#endif
