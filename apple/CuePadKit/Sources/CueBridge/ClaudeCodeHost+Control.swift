#if os(macOS)
import CueStore
import CueText
import Foundation

extension ClaudeHostedSession {
    func host(executable: URL, arguments: [String], directory: URL, environment: [String: String]) async throws -> ChildProcess {
        let process = try await launch(
            executable, ["--permission-prompt-tool", "stdio", "--permission-mode", ClaudeCodeRuntime.hostedMode] + arguments, directory: directory, environment: environment,
            timing: timing)
        stream?.onReply = { [deliveries] in deliveries.replying() }
        return process
    }

    func send(_ message: SessionMessage, in _: Session.ID) async throws {
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.images.isEmpty else {
            throw BridgeError.rejected("empty")
        }
        try await deliver(hosted(ClaudeStream.content(text: message.text, images: message.images), uuid: message.deliveryID), opener: message.opener, asked: message.policy.isPeer)
        // stream-json 不报首条消息，由这里记
        if !message.text.isEmpty, let id {
            bridge?.update(id) { if $0.firstMessage == nil { $0.firstMessage = message.text } }
        }
    }

    func command(_ line: String, opener: TurnOpener?, in _: Session.ID) async throws {
        try await deliver(hosted(.string(line), uuid: opener?.delivery.uuidString), opener: opener)
    }

    private func deliver(_ message: JSONValue, opener: TurnOpener?, asked: Bool = false) async throws {
        try await turns.send(opener: opener, asked: asked, stop: { [self] in try await interrupt() }) { handed in
            try await deliveries.deliver(message["uuid"]?.string ?? "") {
                try put(message)
                handed()
            }
        }
    }

    /// 托管会话发的话：带上 `uuid`（投送请求的 id 落进会话文件），写明 `next`——不写时缺省可能是 `later`，
    /// 要等后台的工作做完才读（实测等到被停下时挪去后台的命令跑完）。
    private func hosted(_ content: JSONValue, uuid: String? = nil) -> JSONValue {
        Self.userMessage(content, extra: ["session_id": "", "uuid": .string(uuid ?? UUID().uuidString), "priority": "next"])
    }

    func abort(_: Session.ID) async throws {
        try await turns.abort { [self] in try await interrupt() }
    }

    func configure(_ config: SessionConfig, in _: Session.ID) async throws {
        let model = config.model, thinking = config.thinking, name = config.name
        guard let id else { throw BridgeError.sessionEnded }
        let stream = try live
        if let model {
            // Claude Code 换模型时先向服务端核对：只有"不支持这个模型"才是模型表里没有，别的（网络、限流、认证、余额）照原话报。
            // 兼容网关不认的模型常只回 400/404 而没有上面的短语（DeepSeek 400："…but you passed <id>"；官方 404："model: <id>"），
            // 但 400 也可能是别的原因（官方余额不足："Your credit balance is too low…"），所以 400/404 还要原文里点了这次的模型 id 才算
            do {
                try await stream.setModel(model.id)
            } catch BridgeError.rejected(let reason) {
                let text = reason.lowercased()
                let unknown = ["unsupported model", "not found", "unknown model", "invalid model"].contains { text.contains($0) }
                    || (["api error: 400", "api error: 404"].contains { text.contains($0) } && text.contains(model.id.lowercased()))
                throw unknown ? BridgeError.unknownModel(.claudeCode) : BridgeError.rejected("failed: \(reason)")
            }
            bridge?.update(id) { session in session.model = session.availableModels.first { $0.key == model } ?? ClaudeCode.model(model.id) }
        }
        if let thinking {
            let effort = try await stream.setEffort(thinking)
            bridge?.update(id) { $0.thinking = Open(rawValue: effort) }
        }
        if let name {
            _ = try await stream.request(["subtype": "rename_session", "title": .string(name)])
            bridge?.update(id) { $0.name = name }
        }
    }

    func answer(_ answer: AnswerValue, to promptID: String, in _: Session.ID) async throws {
        guard let waiting = permission else { throw BridgeError.rejected("no_prompt") }
        let decision = try waiting.permission.decision(answer, to: promptID)
        permission = nil
        try live.write(["type": "control_response", "response": ["subtype": "success", "request_id": .string(waiting.request), "response": decision]])
        turns.facts.questions = []
        publish(at: .now)
    }

    func end(_ id: Session.ID) async throws {
        _ = try live
        processes?.retire(id, link: self)
    }
}
#endif
