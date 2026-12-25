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
        let library = try Fixture(), root = try makeTempDirectory()
        let agent = root.appending(path: "bin/agy")
        try TestScript.install(Self.agy, at: agent)
        let bridge = Bridge(socketDirectory: root.appending(path: "s"))
        let runtime = AgyRuntime(
            bridge: bridge, paths: AgentPaths(pi: PiPaths(agentDirectory: root.appending(path: "pi")), environment: ["HOME": root.path]), store: library.store,
            hostID: "mac", brief: SessionBrief(cuepad: PiProcess.cuepad), agy: { agent },
            locate: { ExecutableLocator(searchDirectories: [agent.deletingLastPathComponent()]) }, transcriptWindow: .infinity)
        try runtime.start()
        do {
            let id = try await runtime.open(in: root, launchToken: "t", name: nil, model: nil, thinking: nil)
            try await bridge.send(SessionMessage(text: "go"), to: id)
            try await eventually("这一轮做完、进了库") {
                try await library.store.indexedSession("s1") != nil && bridge.session(id: id)?.state == .settled
            }
            let session = try #require(try await library.store.indexedSession("s1"))
            #expect(try await runtime.stepDetail(["here"], of: session).command == "echo here")

            try await bridge.end(id)
            await runtime.released("s1")
            try await eventually("终端里那一步的命令") { try await runtime.stepDetail(["terminal"], of: session).command == "echo terminal" }
        } catch {
            await runtime.stop()()
            throw error
        }
        await runtime.stop()()
    }

    private static let agy = """
        #!/usr/bin/python3 -Iu
        import json, sys
        def send(**message): print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)
        def update(**fields): send(method="session/update", params={"sessionId": "s1", "update": fields})
        def step(name):
            update(sessionUpdate="tool_call", toolCallId=name, title="Run", kind="execute", status="completed", rawInput={"command": "echo " + name})
        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            result = {}
            if method == "session/new":
                result = {"sessionId": "s1"}
            elif method == "session/list":
                result = {"sessions": [{"sessionId": "s1", "cwd": "/", "updatedAt": "2026-12-25T00:00:00.000Z"}]}
            elif method == "session/load":
                update(sessionUpdate="user_message_chunk", content={"type": "text", "text": "go"})
                step("here")
                step("terminal")
            elif method == "session/prompt":
                step("here")
                result = {"stopReason": "end_turn"}
            if "id" in message: send(id=message["id"], result=result)
        """
}
#endif
