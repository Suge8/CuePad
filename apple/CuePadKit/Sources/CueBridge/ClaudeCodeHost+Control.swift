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
        try await deliver(hosted(ClaudeStream.content(text: message.text, images: message.images), uuid: message.deliveryID), opener: message.opener)
        // stream-json 不报首条消息，由这里记
        if !message.text.isEmpty, let id {
            bridge?.update(id) { if $0.firstMessage == nil { $0.firstMessage = message.text } }
        }
    }

    func command(_ line: String, opener: TurnOpener?, in _: Session.ID) async throws {
        try await deliver(hosted(.string(line), uuid: opener?.delivery.uuidString), opener: opener)
    }

    private func deliver(_ message: JSONValue, opener: TurnOpener?) async throws {
        try await turns.send(opener: opener, stop: { [self] in try await interrupt() }) { handed in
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
            try await stream.setModel(model.id)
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
        guard waiting.ask.question.promptID == promptID else { throw BridgeError.rejected("stale_prompt") }
        switch waiting.ask.answer(answer) {
        case nil: throw BridgeError.rejected("bad_answer")
        case .next(let ask): present(ask, request: waiting.request)
        case .result(let decision):
            permission = nil
            try live.write(["type": "control_response", "response": ["subtype": "success", "request_id": .string(waiting.request), "response": decision]])
            turns.facts.questions = []
        }
        publish(at: .now)
    }

    func end(_ id: Session.ID) async throws {
        _ = try live
        processes?.retire(id, link: self)
    }
}
#endif
