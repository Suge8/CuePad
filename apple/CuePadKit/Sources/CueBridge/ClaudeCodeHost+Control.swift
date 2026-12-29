#if os(macOS)
import CueStore
import CueText
import Foundation

extension ClaudeHostedSession {
    func host(executable: URL, arguments: [String], directory: URL, environment: [String: String]) async throws -> ChildProcess {
        let process = try await launch(
            executable, ["--permission-prompt-tool", "stdio", "--permission-mode", ClaudeCodeRuntime.hostedMode] + arguments, directory: directory, environment: environment,
            timing: timing)
        stream?.onReply = { [weak self] in self?.working() }
        return process
    }

    func send(_ message: SessionMessage, in _: Session.ID) async throws -> SendOutcome {
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.images.isEmpty else {
            throw BridgeError.rejected(.empty)
        }
        let line = line(message)
        if try await turns.join(message, hand: { [self] in try live.write(line); return true }) { return .joined }
        try await deliver(line, opener: turns.opener(of: message), opens: true)
        // stream-json 不报首条消息，由这里记
        if !message.text.isEmpty, let id {
            bridge?.update(id) { if $0.firstMessage == nil { $0.firstMessage = message.text } }
        }
        return .opened
    }

    private func line(_ message: SessionMessage) -> JSONValue {
        hosted(ClaudeStream.content(text: message.text, images: message.images), uuid: message.deliveryID)
    }

    /// 做完手上这一步并进这一轮（2.1.332 实测）。没有一轮在跑就不交：刚报完 `result` 时交，它会多开一轮。
    func remind(_ note: String, in _: Session.ID) async throws {
        guard turns.running else { throw BridgeError.rejected(.noTurn) }
        try mention(.string(note), uuid: UUID().uuidString.lowercased())
    }

    /// 在跑就并进这一轮，这一轮正好结束的只记进会话（`shouldQuery` 为 false），不因它开一轮；那时它报的 started 不是一轮，按 `uuid` 认出来不理（`received`）。
    private func mention(_ content: JSONValue, uuid: String) throws {
        try live.write(Self.userMessage(content, extra: ["session_id": "", "uuid": .string(uuid), "priority": "next", "shouldQuery": false]))
        reminders.insert(uuid)
    }

    /// /compact、/context 这些它自己就办完，也照样报 started 与 `result`（2.1.332 实测）：模型干了活的才算开了一轮（`working`）。
    func command(_ line: String, opener: TurnOpener?, in _: Session.ID) async throws {
        try await deliver(hosted(.string(line), uuid: opener?.delivery.uuidString), opener: opener, opens: false)
    }

    private func deliver(_ message: JSONValue, opener: TurnOpener?, opens: Bool) async throws {
        try await turns.send(opener: opener, opens: opens, stop: { [self] in try await interrupt() }) { handed in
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
        try await turns.abort { [self] in
            for said in turns.unread { await setAside(said) }
            try await interrupt()
        }
    }

    /// 停下之后它接着办还排着的，又开一轮：Cue 说了、它还没读到的撤回来，换成只记进会话的，他下次开口就读到。
    /// 撤不回的（刚读到、没答理）不耽误停下。它按 `uuid` 认重复、分大小写，撤回过的不再收（2.1.332 实测），所以换成小写的；读回来是同一个编号。
    private func setAside(_ said: SessionMessage) async {
        guard let uuid = said.deliveryID, (try? await live.request(["subtype": "cancel_async_message", "message_uuid": .string(uuid)]))?["cancelled"]?.bool == true,
            (try? mention(ClaudeStream.content(text: said.text, images: said.images), uuid: uuid.lowercased())) != nil else { return }
        turns.forget(said)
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
        guard let waiting = pending.first else { throw BridgeError.rejected(.noPrompt) }
        guard waiting.ask.question.promptID == promptID else { throw BridgeError.rejected(.stalePrompt) }
        switch waiting.ask.answer(answer) {
        case nil: throw BridgeError.rejected(.badAnswer)
        case .next(let ask): pending[0].ask = ask.presented()
        case .result(let decision):
            pending.removeFirst()
            try live.write(["type": "control_response", "response": ["subtype": "success", "request_id": .string(waiting.request), "response": decision]])
        }
        publish(at: .now)
    }

    func end(_ id: Session.ID) async throws {
        _ = try live
        processes?.retire(id, link: self)
    }
}
#endif
