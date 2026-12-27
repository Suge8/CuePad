#if os(macOS)
import CueStore
import Foundation

/// 斜杠命令就是 `/` 开头的一句话（ACP 的约定）。
extension ACPSession: SessionLink {
    func send(_ message: SessionMessage, in _: Session.ID) async throws {
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.images.isEmpty else {
            throw BridgeError.rejected(.empty)
        }
        try await turns.send(opener: message.opener, opens: true, stop: superseding) {
            try prompt(ACPContent.prompt(text: message.text, images: message.images), deliveryID: message.deliveryID)
        }
        if !message.text.isEmpty, let id {
            bridge?.update(id) { if $0.firstMessage == nil { $0.firstMessage = message.text } }
        }
    }

    func remind(_ note: String, in _: Session.ID) async throws {
        guard steerable, let sessionID, try await dialect.steer(note, images: [], session: sessionID, on: live) != nil else { throw BridgeError.rejected(.noTurn) }
    }

    func command(_ line: String, opener: TurnOpener?, in _: Session.ID) async throws {
        try await turns.send(opener: opener, opens: false, stop: superseding) {
            try prompt(ACPContent.prompt(text: line, images: []))
        }
    }

    /// 说下一句之前怎么停下在跑的那一轮；自己接手的那家不用
    private var superseding: (@MainActor () async throws -> Void)? { dialect.takesOver ? nil : cancel }

    func abort(_: Session.ID) async throws {
        try await turns.abort(takingAll: dialect.takesOver, stop: cancel)
    }

    func answer(_ answer: AnswerValue, to promptID: String, in _: Session.ID) async throws {
        guard let asked = pending.first else { throw BridgeError.rejected(.noPrompt) }
        guard asked.ask.question.promptID == promptID else { throw BridgeError.rejected(.stalePrompt) }
        switch asked.ask.answer(answer) {
        case nil:
            throw BridgeError.rejected(.badAnswer)
        case .next(let next): pending[0].ask = next.presented()
        case .result(let result):
            pending.removeFirst()
            try live.respond(to: asked.request, result: result)
        }
        publish()
    }

    func configure(_ config: SessionConfig, in _: Session.ID) async throws {
        let model = config.model, thinking = config.thinking, name = config.name
        do {
            try await choose(model: model.map(agent.modelRef), effort: thinking)
        } catch ACPError.server(ACPError.invalidParams, _) where model != nil {
            throw BridgeError.unknownModel(agent)
        }
        guard let name else { return }
        guard let sessionID, let cwd, try await dialect.rename(name, session: sessionID, cwd: cwd, on: live) else { throw BridgeError.unsupported }
        if let id { bridge?.update(id) { $0.name = name } }
    }

    func end(_ id: Session.ID) async throws {
        _ = try live
        processes?.retire(id, link: self)
    }
}
#endif
