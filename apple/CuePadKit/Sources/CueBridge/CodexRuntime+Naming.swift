#if os(macOS)
import CueStore
import Foundation

/// 写一行字（`OneLiner`）：app-server 没有这样的接口，照 Codex 终端界面自动起名（0.166 起的 `thread_title.rs`）：在承载这个会话的进程里开一个用完不留的临时线程（`ephemeral`，只读、不审批，钩子、工具、MCP 都关），
/// 用输出格式跑一轮拿到 `{line}`，再退订它；只回不写。没点名模型时用这个账号的清单里最新的 Luna（Codex 最便宜的那一档，清单新的排在前），没有就用会话当前的模型。
/// 临时线程报出 `thread/started` 时已记为不是子代理（`notification`），它的推送只到这里（`Tracked.naming`），不进会话。
extension CodexRuntime {
    private static let namingOff = [
        "apps", "code_mode", "code_mode_only", "context_management", "current_time_reminder", "deferred_executor", "goals", "hooks",
        "image_generation", "memories", "multi_agent", "multi_agent_v2", "plugins", "request_permissions_tool", "shell_snapshot",
        "shell_tool", "standalone_web_search", "token_budget", "tool_suggest", "unified_exec", "view_image",
    ]

    public func writesLines(_ id: Session.ID) -> Bool { tracked[id] != nil }

    public func write(_ line: OneLiner, from text: String, by writer: LineWriter, in id: Session.ID) async throws -> String {
        guard let session = tracked[id] else { throw BridgeError.unsupported }
        let rpc = try control(session)
        let cwd = bridge.session(id: id)?.cwd.path(percentEncoded: false) ?? "/"
        let current = bridge.session(id: id)?.model?.key.id
        let models = models ?? []
        let model = models.first { $0.id == writer.model?.id } ?? models.first { $0.id.hasSuffix("-luna") } ?? models.first { $0.id == current }
        return try await withDeadline(line.budget, timing: timing, orThrow: BridgeError.rejected("failed: timeout")) { @MainActor in
            let effective = try await rpc.call("config/read", ["cwd": .string(cwd)])
            var config: [String: JSONValue] = Dictionary(uniqueKeysWithValues: Self.namingOff.map { ("features.\($0)", false) })
            config["web_search"] = "disabled"
            config["mcp_servers"] = .object((effective["config"]?["mcp_servers"]?.object ?? [:]).mapValues { _ in ["enabled": false] })
            var start: [String: JSONValue] = [
                "cwd": .string(cwd), "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never", "config": .object(config),
            ]
            if let model = model?.id ?? current { start["model"] = .string(model) }
            guard let thread = try await rpc.call("thread/start", .object(start))["thread"]?["id"]?.string else {
                throw BridgeError.rejected("failed: no thread")
            }
            let turn = CodexNamingTurn()
            session.naming[thread] = turn
            defer {
                session.naming[thread] = nil
                Task { _ = try? await rpc.call("thread/unsubscribe", ["threadId": .string(thread)]) }
            }
            let prompt = "\(line.instructions)\n\nUser prompt:\n\(text)"
            var params: [String: JSONValue] = [
                "threadId": .string(thread), "input": .array(CodexRPC.input(text: prompt, images: [])),
                "outputSchema": [
                    "type": "object", "required": ["line"], "additionalProperties": false,
                    "properties": ["line": ["type": "string", "minLength": 1, "maxLength": .number(Double(line.limit))]],
                ],
            ]
            if let model, !model.efforts.isEmpty { params["effort"] = .string(CodexModel.effort(writer.thinking.clamped(to: model.efforts))) }
            _ = try await rpc.call("turn/start", .object(params))
            let reply = try await turn.value()
            guard let written = JSONValue.parse(Data(reply.utf8))?["line"]?.string else { throw BridgeError.rejected("failed: not a line") }
            return written
        }
    }
}

@MainActor
final class CodexNamingTurn {
    private var text: String?
    private var result: Result<String, any Error>?
    private var waiter: CheckedContinuation<String, any Error>?

    func receive(_ method: String, _ params: JSONValue) {
        switch method {
        case "item/completed" where params["item"]?["type"]?.string == "agentMessage":
            text = params["item"]?["text"]?.string
        case "turn/completed":
            let status = params["turn"]?["status"]?.string
            guard status == "completed", let text else { return finish(.failure(BridgeError.rejected("failed: \(status ?? "?")"))) }
            finish(.success(text))
        default:
            break
        }
    }

    func value() async throws -> String {
        if let result { return try result.get() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ outcome: Result<String, any Error>) {
        guard result == nil else { return }
        result = outcome
        waiter?.resume(with: outcome)
        waiter = nil
    }
}
#endif
