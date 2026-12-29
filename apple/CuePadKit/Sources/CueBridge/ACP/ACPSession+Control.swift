#if os(macOS)
import CueStore
import Foundation

/// 斜杠命令就是 `/` 开头的一句话（ACP 的约定）。
extension ACPSession: SessionLink {
    func send(_ message: SessionMessage, in _: Session.ID) async throws -> SendOutcome {
        guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !message.images.isEmpty else {
            throw BridgeError.rejected(.empty)
        }
        if try await turns.join(message, hand: { [self] in try await steer(message.text, images: message.images, deliveryID: message.deliveryID) }) { return .joined }
        try await hand(ACPContent.prompt(text: message.text, images: message.images), deliveryID: message.deliveryID, opener: turns.opener(of: message), opens: true)
        if !message.text.isEmpty, let id {
            bridge?.update(id) { if $0.firstMessage == nil { $0.firstMessage = message.text } }
        }
        return .opened
    }

    func remind(_ note: String, in _: Session.ID) async throws {
        guard try await steer(note) else { throw BridgeError.rejected(.noTurn) }
    }

    private func steer(_ text: String, images: [MessageImage] = [], deliveryID: String? = nil) async throws -> Bool {
        guard steerable, let sessionID,
              let steer = try await dialect.steer(text, images: images, deliveryID: deliveryID, session: sessionID, on: live) else { return false }
        if let taken = steers.add(deliveryID.flatMap(UUID.init(uuidString:)) ?? UUID(), text: text, claim: steer.claim) { emit(.received(taken)) }
        return true
    }

    func command(_ line: String, opener: TurnOpener?, in _: Session.ID) async throws {
        try await hand(ACPContent.prompt(text: line, images: []), opener: opener, opens: false)
    }

    private func hand(_ blocks: [JSONValue], deliveryID: String? = nil, opener: TurnOpener?, opens: Bool) async throws {
        if reporter != nil {
            try await say(blocks, deliveryID: deliveryID, by: opener)
        } else {
            try await turns.send(opener: opener, opens: opens, stop: { [self] in try cancel() }) { try prompt(blocks, deliveryID: deliveryID) }
        }
    }

    func abort(_: Session.ID) async throws {
        if let reporter, let sessionID { return try await reporter.stop(session: sessionID, on: live) }
        try await turns.abort { [self] in try cancel() }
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
