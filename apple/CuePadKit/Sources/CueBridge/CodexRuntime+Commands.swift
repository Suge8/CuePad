#if os(macOS)
import CueStore
import CueText
import Foundation

extension CodexRuntime {
    public func send(_ message: SessionMessage, in id: Session.ID) async throws -> SendOutcome {
        guard let session = tracked[id] else { throw BridgeError.unknownSession(id) }
        let input = Self.input(message.text, images: message.images, skills: session.skills), client = CodexHistory.clientID(for: message.deliveryID)
        if try await session.turns.join(message, hand: { try await session.driver.steer(input, client: client) }) { return .joined }
        try await deliver(input, clientID: client, opener: session.turns.opener(of: message), to: session)
        return .opened
    }

    public func remind(_ note: String, in id: Session.ID) async throws {
        guard let session = tracked[id] else { throw BridgeError.unknownSession(id) }
        guard try await session.driver.steer(CodexRPC.input(text: note, images: []), client: CodexHistory.clientID(for: nil)) else { throw BridgeError.rejected(.noTurn) }
    }

    static func input(_ text: String, images: [MessageImage], skills: [(name: String, path: String)]) -> [JSONValue] {
        let head = text.prefix { !$0.isWhitespace }
        guard head.hasPrefix("/skill:"), let skill = skills.first(where: { "/skill:\($0.name)" == head }) else {
            return CodexRPC.input(text: text, images: images)
        }
        let rest = text.dropFirst(head.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return [["type": "skill", "name": .string(skill.name), "path": .string(skill.path)]] + CodexRPC.input(text: rest, images: images)
    }

    /// 以这句开新一轮（`HostedTurns.send`）：停下等这一轮真的中止了才回（`CodexDriver.interrupt`），
    /// 所以紧接着的 `turn/start` 开的是新一轮——它碰上还在跑的一轮会变成插话（压缩那一轮则拒收）。
    func deliver(_ input: [JSONValue], clientID: String, opener: TurnOpener?, to session: Tracked) async throws {
        try await session.turns.send(opener: opener, opens: true, stop: { [self] in try await interrupt(session) }) {
            try await turnStart(session, input, options: ["clientUserMessageId": .string(clientID)])
        }
    }

    public func command(_ line: String, opener: TurnOpener?, in id: Session.ID) async throws {
        guard let session = tracked[id] else { throw BridgeError.unknownSession(id) }
        let slash = try SlashLine(line)
        let name = slash.name, argument = slash.argument
        switch name {
        case "compact":
            try await session.turns.send(opener: opener, opens: false, stop: { [self] in try await interrupt(session) }) {
                try await call(session, "thread/compact/start", ["threadId": .string(session.threadID)])
            }
        case "name":
            guard !argument.isEmpty else { throw BridgeError.rejected(.missingArgument) }
            try await configure(SessionConfig(name: argument), in: id)
        case "model":
            guard !argument.isEmpty else { throw BridgeError.rejected(.missingArgument) }
            try await configure(SessionConfig(model: ModelKey(provider: CodexModel.provider, id: argument)), in: id)
        case "plan", "default":
            try await collaborate(name == "plan" ? "plan" : "default", in: session)
            if !argument.isEmpty {
                try await deliver(CodexRPC.input(text: argument, images: []), clientID: CodexHistory.clientID(for: nil), opener: opener, to: session)
            }
        case _ where name.hasPrefix("skill:"):
            try await deliver(Self.input(line, images: [], skills: session.skills), clientID: CodexHistory.clientID(for: nil), opener: opener, to: session)
        default:
            throw BridgeError.rejected(.unknownCommand)
        }
    }

    /// 实验接口。模型与强度照会话此刻的，说明用这个模式内置的。
    private func collaborate(_ mode: String, in session: Tracked) async throws {
        let current = bridge.session(id: session.id)
        guard let model = current?.model?.key.id else { throw BridgeError.rejected("failed: " + String(localized: "无法确定会话使用的模型")) }
        var settings: [String: JSONValue] = ["model": .string(model), "developer_instructions": .null]
        if case .known(let level)? = current?.thinking { settings["reasoning_effort"] = .string(CodexModel.effort(level)) }
        try await call(session, "thread/settings/update", [
            "threadId": .string(session.threadID), "collaborationMode": ["mode": .string(mode), "settings": .object(settings)],
        ])
    }

    public func abort(_ id: Session.ID) async throws {
        guard let session = tracked[id] else { throw BridgeError.unknownSession(id) }
        try await session.turns.abort { [self] in try await interrupt(session) }
    }

    private func interrupt(_ session: Tracked) async throws {
        if let ending = session.ending {
            ending.cancel()
            session.ending = nil
            session.turns.apply(.turnFinished)
            return publish(session)
        }
        do {
            try await session.driver.interrupt()
        } catch CodexRPCError.server(_, let message) {
            throw BridgeError.rejected("failed: \(message)")
        }
        // 它停下就把没读到的插话丢掉：Cue 说的写进会话，他下次开口就读到。先取走再写：停下后紧接着说一句，两边都等到同一次停下、都走到这里
        while let said = session.turns.unread.first {
            session.turns.forget(said)
            do {
                try await session.driver.mention(said.text, images: said.images, id: CodexHistory.itemID(for: said.deliveryID))
            } catch {
                Self.log.error("停下时没读到的一句没写进会话，丢了：\(String(describing: error), privacy: .public)")
            }
        }
    }

    public func configure(_ config: SessionConfig, in id: Session.ID) async throws {
        let model = config.model, thinking = config.thinking, name = config.name
        guard let session = tracked[id] else { throw BridgeError.unknownSession(id) }
        if let name {
            try await call(session, "thread/name/set", ["threadId": .string(session.threadID), "name": .string(name)])
            bridge.update(id) { $0.name = name }
        }
        guard model != nil || thinking != nil || config.fast != nil else { return }
        let rpc = try control(session)
        // 会话开着时才出的模型不在头一次问来的清单里：再问一次
        if models == nil || model.map({ wanted in models?.contains { $0.id == wanted.id } != true }) == true { models = try await CodexModel.list(rpc) }
        let target = model?.id ?? bridge.session(id: id)?.model?.key.id
        let entry = models?.first { $0.id == target }
        if model != nil, entry == nil { throw BridgeError.unknownModel(.codex) }
        var settings: [String: JSONValue] = ["threadId": .string(session.threadID)]
        if let model { settings["model"] = .string(model.id) }
        if let thinking { settings["effort"] = .string(CodexModel.effort(thinking.clamped(to: entry?.efforts ?? []))) }
        if let fast = config.fast { settings["serviceTier"] = fast ? "priority" : "default" }
        else if model != nil, entry?.supportsFast == false, bridge.session(id: id)?.fast != false { settings["serviceTier"] = "default" }
        try await call(session, "thread/settings/update", .object(settings))
        // 回应只说排进了队（0.167 源码注释：要等 `thread/settings/updated`），这时读线程实测（负载高时）一成多还是改之前的：照它接受的显示，托管会话随那条通知校正
        bridge.update(id) { s in
            if model != nil, let entry { s.model = entry.option }
            if let effort = settings["effort"]?.string { s.thinking = CodexModel.thinking(effort) }
            if let tier = settings["serviceTier"]?.string { s.fast = tier == "priority" }
        }
    }

    public func end(_ id: Session.ID) throws {
        guard tracked[id] != nil else { throw BridgeError.unknownSession(id) }
        processes.retire(id, link: self)
    }

    /// 说明（`brief`）随每一轮给，Codex 按名字存着，没变就不再写进对话。不经 `developerInstructions`：接着的会话只认开它时的那份，
    /// `thread/resume` 新给的不进对话（0.180.0 实测）。
    func turnStart(_ session: Tracked, _ input: [JSONValue], options: [String: JSONValue] = [:]) async throws {
        session.sentAt = .now
        let options = options.merging(["additionalContext": ["cuepad": ["value": .string(brief.text), "kind": "application"]]]) { $1 }
        do {
            try await session.driver.startTurn(input, options: options)
        } catch {
            session.sentAt = nil
            if case CodexRPCError.server(_, let message) = error { throw BridgeError.rejected("failed: \(message)") }
            throw error
        }
    }

    func call(_ session: Tracked, _ method: String, _ params: JSONValue) async throws {
        do {
            try await control(session).call(method, params)
        } catch CodexRPCError.server(_, let message) {
            throw BridgeError.rejected("failed: \(message)")
        }
    }
}
#endif
