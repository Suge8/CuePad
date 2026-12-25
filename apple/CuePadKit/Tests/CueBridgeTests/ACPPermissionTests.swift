#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import Testing
@testable import CueBridge

/// ACP 的 Agent 只给“总是允许”、没给“只允许这一次”时用户看到的批准（装着的各家都给 allow_once，真 Agent 走不到这条，照协议的请求喂给它）
struct ACPPermissionTests {
    /// 拒绝排第一个：卡上第一个按钮、Mac 上的数字键 1 拒掉这一次，不假思索的一下不让同类请求以后都不再问
    @Test func anAlwaysOnlyApprovalListsRejectFirstAndItsFirstButtonRejects() throws {
        let params: JSONValue = ["toolCall": ["title": "bash", "rawInput": ["command": "rm -rf build/"]], "options": [
            ["optionId": "always", "kind": "allow_always", "name": "Yes, and don't ask again for bash commands"],
            ["optionId": "no", "kind": "reject_once", "name": "No"],
        ]]
        let ask = AgentAsk.permission(params, agent: .grok, dialect: GrokDialect())
        #expect(ask.question.kind == .known(.select) && ask.question.options == [PermissionWording.reject, PermissionWording.allowAlways])
        guard case .result(let reply) = try #require(ask.answer(.option(ask.question.options[0]))) else { throw Unexpected() }
        #expect(reply == ["outcome": ["outcome": "selected", "optionId": "no"]])
    }

    /// 协议允许 Agent 同时发几条请求（真 Grok 1.0.92 是逐条问，照协议喂给它）：一条条问，各收到自己的那个答案，后来的不把前一条顶成“已取消”
    @MainActor @Test func approvalsThatArriveTogetherAreAskedOneAfterTheOther() async throws {
        let root = try makeTempDirectory()
        let work = root.appending(path: "work", directoryHint: .isDirectory), agent = root.appending(path: "bin/grok")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try TestScript.install(Self.asksTwice, at: agent)
        let bridge = Bridge(socketDirectory: root.appending(path: "s"))
        let paths = AgentPaths(pi: PiPaths(agentDirectory: root.appending(path: "pi")), environment: ["HOME": root.path, "GROK_HOME": root.path])
        let runtime = GrokRuntime(
            bridge: bridge, paths: paths, brief: SessionBrief(cuepad: PiProcess.cuepad), grok: { agent },
            locate: { ExecutableLocator(searchDirectories: [agent.deletingLastPathComponent()]) })
        try runtime.start()
        do {
            let id = try await runtime.open(in: work, launchToken: "t", name: nil, model: nil, thinking: nil)
            try await bridge.send(SessionMessage(text: "go"), to: id)
            try await eventually("两条都到了") { bridge.session(id: id)?.name == "both asked" }
            for (command, allow) in [("make a", true), ("make b", false)] {
                try await eventually("问 \(command)") { bridge.session(id: id)?.question?.text.contains(command) == true }
                try await bridge.answer(.confirmed(allow), to: try #require(bridge.session(id: id)?.question?.promptID), in: id)
            }
            try await eventually("这一轮做完") { bridge.session(id: id)?.state == .settled }
            #expect(try String(contentsOf: work.appending(path: "answers"), encoding: .utf8) == "a=yes b=no")
        } catch {
            await runtime.stop()()
            throw error
        }
        await runtime.stop()()
    }

    private static let asksTwice = """
        #!/usr/bin/python3 -Iu
        import json, sys
        answers, prompt = {}, None
        def send(**message): print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)
        for line in sys.stdin:
            message = json.loads(line)
            method = message.get("method")
            if method == "session/new":
                send(id=message["id"], result={"sessionId": "s1"})
            elif method == "session/prompt":
                prompt = message["id"]
                for name in "ab":
                    send(id=name, method="session/request_permission", params={
                        "sessionId": "s1", "toolCall": {"toolCallId": name, "title": "bash", "rawInput": {"command": "make " + name}},
                        "options": [{"optionId": "yes", "kind": "allow_once", "name": "Yes"}, {"optionId": "no", "kind": "reject_once", "name": "No"}]})
                send(method="session/update", params={"sessionId": "s1", "update": {"sessionUpdate": "session_info_update", "title": "both asked"}})
            elif method is None:
                outcome = message["result"]["outcome"]
                answers[message["id"]] = outcome.get("optionId", outcome["outcome"])
                if len(answers) == 2:
                    open("answers", "w").write(" ".join(f"{name}={answers[name]}" for name in "ab"))
                    send(id=prompt, result={"stopReason": "end_turn"})
            elif "id" in message:
                send(id=message["id"], result={})
        """

    struct Unexpected: Error {}
}
#endif
