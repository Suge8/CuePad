#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// Antigravity 只连 Google 的服务，没有能指到假模型的入口（`RealAgents.kinds`）：这里的 `agy acp` 是照协议演的脚本
struct AgyRuntimeTests {
    /// 在 CuePad 里结束的会话，之后在终端里接着做了一步：点开那一步看得到它跑的命令
    @MainActor @Test func aStepDoneInATerminalAfterTheSessionEndedShowsItsDetail() async throws {
        try await withAgy { runtime, bridge, store, root in
            try runtime.start()
            let session = try await converse(runtime, bridge, store, in: root)
            #expect(try await runtime.stepDetail(["here"], of: session).command == "echo here")

            try await bridge.end(try #require(bridge.session(sessionID: "s1")?.id))
            await runtime.released("s1", last: nil)
            try await eventually("终端里那一步的命令") { try await runtime.stepDetail(["terminal"], of: session).command == "echo terminal" }
        }
    }

    /// 启动时列会话的工夫里新开了一条：列表里还没有它，不当成已被删掉的清走
    @MainActor @Test func aSessionOpenedWhileTheListIsBeingReadIsKept() async throws {
        try await withAgy { runtime, bridge, store, root in
            let deleted = IndexedSession(id: "deleted", path: AgyRuntime.path("deleted"), cwd: "/", title: "删掉了的", lastActivityAt: .now, agent: .agy)
            try await store.upsertSession(deleted, host: "mac")
            let hold = root.appending(path: "hold")
            try Data().write(to: hold)
            try runtime.start()
            try await eventually("列表读到了、还没交回") { FileManager.default.fileExists(atPath: root.appending(path: "listed").path) }
            _ = try await converse(runtime, bridge, store, in: root)
            try FileManager.default.removeItem(at: hold)
            try await eventually("列完，列表里没有的清掉") { try await store.indexedSession("deleted") == nil }
            #expect(try await store.indexedSession("s1") != nil)
        }
    }

    /// 会话一直开着，安静满 7 天，库里的对话清掉了：又说一句，之前说的也补回来；结束之后又清掉的，点开它也补回来
    @MainActor @Test func anOpenSessionWhoseConversationWasCleanedUpComesBackWhole() async throws {
        try await withAgy { runtime, bridge, store, root in
            try runtime.start()
            _ = try await converse(runtime, bridge, store, in: root)
            try await store.pruneMessages(olderThan: 7 * 86_400, now: .now + 8 * 86_400)
            #expect(try await store.chatMessages(of: "s1").isEmpty)

            try await bridge.send(SessionMessage(text: "again"), to: try #require(bridge.session(sessionID: "s1")?.id))
            try await eventually("又说的那句进了库") { try await store.chatMessages(of: "s1").last?.text == "again" }
            #expect(try await store.chatMessages(of: "s1").map(\.text) == ["go", "again"])

            try await bridge.end(try #require(bridge.session(sessionID: "s1")?.id))
            await runtime.released("s1", last: nil)
            try await store.pruneMessages(olderThan: 7 * 86_400, now: .now + 8 * 86_400)
            #expect(try await store.chatMessages(of: "s1").isEmpty)
            try await eventually("点开的补回来了") {
                try await runtime.restoreTranscript(of: try #require(try await store.indexedSession("s1")))
                return try await store.chatMessages(of: "s1").first?.text == "go"
            }
        }
    }

    /// 重列时读到的那份回放还没写回，会话在 CuePad 里接着说了一轮、又结束了
    @MainActor @Test func aReplayReadBeforeANewRoundDoesNotRollTheSummaryBack() async throws {
        try await withAgy { runtime, bridge, store, root in
            let old = IndexedSession(id: "s1", path: AgyRuntime.path("s1"), cwd: root.path, lastActivityAt: .now.addingTimeInterval(-60), agent: .agy)
            try await store.upsertSession(old, host: "mac")
            try await store.upsertSession(IndexedSession(id: "deleted", path: AgyRuntime.path("deleted"), cwd: "/", lastActivityAt: .now, agent: .agy), host: "mac")
            let hold = root.appending(path: "holdReplay")
            try Data().write(to: hold)
            try runtime.start()
            try await eventually("重列读到旧的一轮、还没读完") { FileManager.default.fileExists(atPath: root.appending(path: "replaying").path) }
            let id = try await runtime.resume(old)
            try await bridge.send(SessionMessage(text: "again"), to: id)
            try await eventually("新的一轮进了库") { try await store.sessionState("s1")?.lastPrompt == "again" }
            try await bridge.end(id)
            await runtime.released("s1", last: nil)
            try FileManager.default.removeItem(at: hold)
            try await eventually("重列完了") { try await store.indexedSession("deleted") == nil }
            #expect(try await store.sessionState("s1")?.lastPrompt == "again")
        }
    }

    /// 点开七天外的旧会话，读着的工夫里正好重列：对话照补，名字与时刻用重列的；列表里没有它了，就不写回来
    @MainActor @Test(arguments: [false, true]) func aConversationReadWhileRelistingFillsOnlyWhatIsStillThere(deleted: Bool) async throws {
        try await withAgy(transcriptWindow: 7 * 86_400) { runtime, _, store, root in
            let opened = IndexedSession(
                id: "s1", path: AgyRuntime.path("s1"), cwd: root.path, title: "旧名", lastActivityAt: .now.addingTimeInterval(-20 * 86_400), agent: .agy)
            try await store.upsertSession(opened, host: "mac")
            let hold = root.appending(path: "holdOpened")
            try Data().write(to: hold)
            let restoring = Task { try await runtime.restoreTranscript(of: opened) }
            try await eventually("读到了、还没读完") { FileManager.default.fileExists(atPath: root.appending(path: "replaying").path) }
            if deleted { try Data().write(to: root.appending(path: "deleted")) }
            try runtime.start()
            try await eventually("重列过了") { try await store.indexedSession("s1")?.title != "旧名" }
            let listed = try await store.indexedSession("s1")
            #expect(listed?.title == (deleted ? nil : "新名"))
            try FileManager.default.removeItem(at: hold)
            try await restoring.value
            #expect(try await store.indexedSession("s1") == listed)
            #expect(try await store.chatMessages(of: "s1").map(\.text) == (deleted ? [] : ["go"]))
        }
    }

    /// 手机点开、还读着的工夫里，他在 CuePad 里接着说了一轮，库里的又被清掉：写手上那份整段，不写读回来的旧的
    @MainActor @Test func aConversationPickedUpWhileItIsBeingReadIsWrittenFromTheOpenOne() async throws {
        try await withAgy { runtime, bridge, store, root in
            let opened = IndexedSession(id: "s1", path: AgyRuntime.path("s1"), cwd: root.path, lastActivityAt: .now.addingTimeInterval(-20 * 86_400), agent: .agy)
            try await store.upsertSession(opened, host: "mac")
            let hold = root.appending(path: "holdOpened")
            try Data().write(to: hold)
            let restoring = Task { try await runtime.restoreTranscript(of: opened) }
            try await eventually("读到了、还没读完") { FileManager.default.fileExists(atPath: root.appending(path: "replaying").path) }
            let id = try await runtime.resume(opened)
            try await bridge.send(SessionMessage(text: "again"), to: id)
            try await eventually("新的一轮进了库") { try await store.sessionState("s1")?.lastPrompt == "again" && bridge.session(id: id)?.state == .settled }
            try await store.pruneMessages(olderThan: 7 * 86_400, now: .now + 8 * 86_400)
            try FileManager.default.removeItem(at: hold)
            try await restoring.value
            #expect(try await store.chatMessages(of: "s1").map(\.text) == ["go", "again"])
            #expect(try await store.sessionState("s1")?.lastPrompt == "again")
        }
    }

    /// 只问一句的小会话：说明追加在系统提示后面，来要权限的不给，会话落在用完就删的目录里
    @MainActor @Test func askingOnceKeepsOutOfTheUsersHistoryAndGrantsNothing() async throws {
        let root = try makeTempDirectory(), agent = root.appending(path: "bin/agy")
        try TestScript.install(Self.asked, at: agent)
        let config = CueBrainConfig(
            runtime: .agy, executable: agent, model: nil, effort: nil, systemPrompt: "Say hi.", workingDirectory: root, mcp: [], environment: ["HOME": root.path])
        let said = try await config.ask("log", within: .seconds(20)).split(separator: "|").map(String.init)
        #expect(said.first == "Say hi." && said.dropFirst().first == "cancelled")
        let home = try #require(said.last)
        #expect(home.hasPrefix(FileManager.default.temporaryDirectory.path) && !FileManager.default.fileExists(atPath: home))
    }

    private static let asked = """
        #!/usr/bin/python3 -Iu
        import json, os, sys
        def send(**message): print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)
        home = next(a.split("=", 1)[1] for a in sys.argv if a.startswith("--gemini_dir="))
        assert os.path.isdir(home)
        for line in sys.stdin:
            message = json.loads(line)
            method, result = message.get("method"), {}
            if method == "session/new":
                told = message["params"]["_meta"]["antigravity"]["systemPrompt"]["append"]
                result = {"sessionId": "s1"}
            elif method == "session/prompt":
                turn = message["id"]
                send(id="p", method="session/request_permission", params={"sessionId": "s1", "toolCall": {"toolCallId": "t", "title": "Run", "kind": "execute"},
                    "options": [{"optionId": "ok", "name": "Allow", "kind": "allow_once"}]})
                continue
            elif message.get("id") == "p":
                said = "|".join([told, message["result"]["outcome"]["outcome"], home])
                send(method="session/update", params={"sessionId": "s1", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": said}}})
                send(id=turn, result={"stopReason": "end_turn"})
                continue
            if "id" in message: send(id=message["id"], result=result)
        """

    @MainActor private func converse(_ runtime: AgyRuntime, _ bridge: Bridge, _ store: CueStore, in root: URL) async throws -> IndexedSession {
        let id = try await runtime.open(in: root, launchToken: "t", name: nil, model: nil, thinking: nil)
        try await bridge.send(SessionMessage(text: "go"), to: id)
        try await eventually("这一轮做完、进了库") { try await store.indexedSession("s1") != nil && bridge.session(id: id)?.state == .settled }
        return try #require(try await store.indexedSession("s1"))
    }

    @MainActor private func withAgy(
        transcriptWindow: TimeInterval = .infinity, _ body: (AgyRuntime, Bridge, CueStore, URL) async throws -> Void
    ) async throws {
        let library = try Fixture(), root = try makeTempDirectory()
        let agent = root.appending(path: "bin/agy")
        try TestScript.install(Self.agy, at: agent)
        let bridge = Bridge(socketDirectory: root.appending(path: "s"))
        let runtime = AgyRuntime(
            bridge: bridge, paths: AgentPaths(pi: PiPaths(agentDirectory: root.appending(path: "pi")), environment: ["HOME": root.path]), store: library.store,
            hostID: "mac", brief: SessionBrief(cuepad: PiProcess.cuepad), agy: { agent },
            locate: { ExecutableLocator(searchDirectories: [agent.deletingLastPathComponent()]) }, transcriptWindow: transcriptWindow)
        do { try await body(runtime, bridge, library.store, root) } catch {
            await runtime.stop()()
            throw error
        }
        await runtime.stop()()
    }

    private static let agy = """
        #!/usr/bin/python3 -Iu
        import json, os, sys, time
        here = os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[0])))
        def send(**message): print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)
        def update(**fields): send(method="session/update", params={"sessionId": "s1", "update": fields})
        def step(name):
            update(sessionUpdate="tool_call", toolCallId=name, title="Run", kind="execute", status="completed", rawInput={"command": "echo " + name})
        def held(name): return os.path.exists(os.path.join(here, name))
        listing = False
        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            result = {}
            if method == "session/new":
                result = {"sessionId": "s1"}
            elif method == "session/list":
                listing = True
                at = time.time() - (10 * 86400 if held("holdOpened") else 0)
                s1 = {"sessionId": "s1", "cwd": here, "title": "新名", "updatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(at))}
                result = {"sessions": [s1] if (held("holdReplay") or held("holdOpened")) and not held("deleted") else []}
                open(os.path.join(here, "listed"), "w").close()
                while held("hold"): time.sleep(0.01)
            elif method == "session/load":
                update(sessionUpdate="user_message_chunk", content={"type": "text", "text": "go"})
                step("here")
                step("terminal")
                hold = "holdReplay" if listing else "holdOpened"
                if held(hold) and not held("replaying"):
                    open(os.path.join(here, "replaying"), "w").close()
                    while held(hold): time.sleep(0.01)
            elif method == "session/prompt":
                step("here")
                result = {"stopReason": "end_turn"}
            if "id" in message: send(id=message["id"], result=result)
        """
}
#endif
