#if os(macOS)
import CueStore
import Foundation

extension OpenCodeRuntime {
    private func live(_ id: Session.ID) async throws -> (Connection, Tracked, String) {
        guard let current = connection else { throw BridgeError.sessionEnded }
        if !current.ready { _ = try await ensureService() }
        guard let connection, connection === current, let sessionID = bridge.session(id: id)?.sessionID, let tracked = sessions[sessionID], tracked.online else {
            throw BridgeError.sessionEnded
        }
        return (connection, tracked, sessionID)
    }

    /// `interrupt` 受理即回、清掉这一轮已记下的唤醒，之后收进来的话在被停下的这一轮收尾时开出新一轮（服务的 `SessionRunCoordinator`），所以不会并进被停下的这一轮。
    /// 原生的 `interrupt?resume=true` 是“先收话再打断”：两次请求之间这一轮到了步骤边界就会把话读进将被停下的这一轮，不用。
    public func send(_ message: SessionMessage, in id: Session.ID) async throws {
        let (connection, tracked, sessionID) = try await live(id)
        if let said = message.deliveryID.map(Self.messageID), try await holds(said, sessionID, connection) { return }
        if try await tracked.turns.join(message, hand: { [self] in try await prompt(message, sessionID, connection); return true }) { return }
        try await tracked.turns.send(opener: tracked.turns.opener(of: message), opens: true, stop: { [self] in try await interrupt(sessionID, connection) }) {
            try await prompt(message, sessionID, connection)
        }
    }

    private static func messageID(_ delivery: String) -> String { "msg_" + delivery.replacing("-", with: "").lowercased() }

    /// 这句交过了：读进了对话，或还在收件箱里。再交一次会先停下在跑的一轮，那一轮可能就是它开的
    private func holds(_ message: String, _ sessionID: String, _ connection: Connection) async throws -> Bool {
        struct Item: Decodable, Sendable { var id: String }
        do {
            try await connection.client.call("GET", "/api/session/\(sessionID)/message/\(message)")
            return true
        } catch let error as OpenCodeAPIError where error.status == 404 {
            return try await connection.client.get(OpenCodeData<[Item]>.self, "/api/session/\(sessionID)/inbox").data.contains { $0.id == message }
        }
    }

    /// 回了就已写进它的收件箱：读到之前服务崩了、停了，重开自己接着读（2.6.7 实测）。
    private func prompt(_ message: SessionMessage, _ sessionID: String, _ connection: Connection) async throws {
        struct File: Encodable { var uri: String }
        struct Metadata: Encodable { var cuepadDelivery: String }
        struct Prompt: Encodable { var id: String?; var text: String; var files: [File]; var metadata: Metadata? }
        let prompt = Prompt(
            id: message.deliveryID.map(Self.messageID), text: message.text, files: message.images.map { File(uri: $0.dataURL) },
            metadata: message.deliveryID.map(Metadata.init))
        try await connection.client.call("POST", "/api/session/\(sessionID)/prompt", body: prompt)
    }

    /// `resume` 为 false：歇着时只记下，不开一轮。
    public func remind(_ note: String, in id: Session.ID) async throws {
        let (connection, _, sessionID) = try await live(id)
        struct Note: Encodable { var text: String; var delivery = "steer"; var resume = false }
        try await connection.client.call("POST", "/api/session/\(sessionID)/synthetic", body: Note(text: note))
    }

    public func command(_ line: String, opener: TurnOpener?, in id: Session.ID) async throws {
        let (connection, tracked, sessionID) = try await live(id)
        let slash = try SlashLine(line)
        let name = slash.name, arguments = slash.argument
        if name == Self.compact {
            struct Compact: Encodable {}
            return try await tracked.turns.send(opener: opener, opens: false, stop: { [self] in try await interrupt(sessionID, connection) }) {
                try await connection.client.call("POST", "/api/session/\(sessionID)/compact", body: Compact())
            }
        }
        struct Command: Encodable { var name: String; var text: String }
        try await tracked.turns.send(opener: opener, opens: true, stop: { [self] in try await interrupt(sessionID, connection) }) {
            sessions[sessionID]?.parser.awaitCommand()
            do {
                try await connection.client.call("POST", "/api/session/\(sessionID)/command", body: Command(name: name, text: arguments))
            } catch {
                sessions[sessionID]?.parser.commandFailed()
                guard let error = error as? OpenCodeAPIError else { throw error }
                throw BridgeError.rejected(error.tag == "CommandNotFoundError" ? "unknown_command" : "failed: \(error.message)")
            }
        }
    }

    public func abort(_ id: Session.ID) async throws {
        let (connection, tracked, sessionID) = try await live(id)
        try await tracked.turns.abort { [self] in try await interrupt(sessionID, connection) }
    }

    /// 在不在跑由服务判断（歇着时是空操作），不看事件流推出的忙闲。
    private func interrupt(_ sessionID: String, _ connection: Connection) async throws {
        try await connection.client.call("POST", "/api/session/\(sessionID)/interrupt")
    }

    func reply(_ decision: String, to permission: String, in sessionID: String, _ connection: Connection) async throws {
        struct Reply: Encodable { var decision: String }
        try await connection.client.call("POST", "/api/session/\(sessionID)/permission/\(permission)/reply", body: Reply(decision: decision))
    }

    /// 答过的这一问随即收起：它的 `permission.replied`、`form.replied` 走事件流，与这次回复不在一条连接上，会晚到；
    /// 在那之前再答一次，服务已不认这一问（404/409）。服务说它已了结的，同样收起，报“问题已不在等”。
    public func answer(_ answer: AnswerValue, to promptID: String, in id: Session.ID) async throws {
        let (connection, tracked, sessionID) = try await live(id)
        guard let question = tracked.facts.questions.first(where: { $0.promptID == promptID }), let target = Self.parse(promptID) else {
            throw BridgeError.rejected(.stalePrompt)
        }
        let next: Question?
        do {
            if target.kind == .permission {
                next = nil
                try await reply(answer, toPermission: target.id, in: target.sessionID, connection)
            } else {
                next = try await fill(answer, to: question, target, of: sessionID, connection)
            }
        } catch let error as OpenCodeAPIError where Self.settled.contains(error.tag ?? "") {
            await change(sessionID, connection) { $0.facts.questions.removeAll { $0.promptID == promptID } }
            throw BridgeError.rejected(.stalePrompt)
        }
        // 同一张表单的下一题留在原来的位置，不排到别的批准后面
        await change(sessionID, connection) { $0.facts.questions = $0.facts.questions.compactMap { $0.promptID == promptID ? next : $0 } }
    }

    private static let settled: Set = ["PermissionNotFoundError", "FormNotFoundError", "FormAlreadySettledError"]

    private func reply(_ answer: AnswerValue, toPermission id: String, in sessionID: String, _ connection: Connection) async throws {
        let decision = switch PermissionWording.decision(answer) {
        case .once: "once"
        case .always: "always"
        case .reject: "reject"
        case nil: throw BridgeError.rejected(.badAnswer)
        }
        try await reply(decision, to: id, in: sessionID, connection)
    }

    /// 填上表单的这一栏：后面还有就记下、交回下一题；都填完了一起交。
    private func fill(
        _ answer: AnswerValue, to question: Question, _ target: (kind: PromptKind, sessionID: String, id: String, step: Int), of tracked: String,
        _ connection: Connection
    ) async throws -> Question? {
        let forms = try await connection.client.get(OpenCodeData<[OpenCodeForm]>.self, "/api/session/\(target.sessionID)/form").data
        guard let form = forms.first(where: { $0.id == target.id }), form.fields.indices.contains(target.step) else {
            await change(tracked, connection) { $0.close(form: target.id, of: target.sessionID) }
            throw BridgeError.rejected(.stalePrompt)
        }
        let field = form.fields[target.step]
        let value: OpenCodeAnswer
        if case .confirmed(let yes) = answer, question.kind == .known(.confirm) {
            value = .bool(yes)
        } else {
            guard let said = question.taking(answer) else { throw BridgeError.rejected(.badAnswer) }
            let values = said.map { label in field.options?.first { $0.label == label }?.value ?? label }
            value = question.multiple == true ? .strings(values) : .string(values[0])
        }
        let answers = (sessions[tracked]?.answered[form.id] ?? [:]).merging([field.key: value]) { $1 }
        let next = target.step + 1
        if form.fields.indices.contains(next) {
            await change(tracked, connection, publishing: false) { $0.answered[form.id] = answers }
            return Self.question(form, at: next)
        }
        struct Reply: Encodable { var answer: [String: OpenCodeAnswer] }
        try await connection.client.call("POST", "/api/session/\(target.sessionID)/form/\(target.id)/reply", body: Reply(answer: answers))
        return nil
    }

    public func configure(_ config: SessionConfig, in id: Session.ID) async throws {
        let model = config.model, thinking = config.thinking, name = config.name
        let (connection, tracked, sessionID) = try await live(id)
        if let name {
            struct Update: Encodable { var title: String }
            try await connection.client.call("PATCH", "/api/session/\(sessionID)", body: Update(title: name))
        }
        if model != nil || thinking != nil {
            let current = tracked.info.model
            let key = model ?? current.map { ModelKey(provider: $0.providerID, id: $0.id) }
            guard let target = try await self.model(key, in: tracked.directory, connection.client) else { throw BridgeError.unknownModel(.opencode) }
            let variants = (target.variants ?? []).map(\.id)
            let variant: String? = if let thinking { target.variant(for: thinking) }
                else { current?.variant.flatMap { variants.contains($0) ? $0 : nil } }
            struct Switch: Encodable { var model: OpenCodeModelRef }
            try await connection.client.call("POST", "/api/session/\(sessionID)/model", body: Switch(model: target.ref(variant)))
        }
    }

    /// 不给 `key` 是这个目录的默认模型：没指定过模型的会话 `model` 是空的，发话时服务用的就是它。
    /// 开会话紧接着配模型时这个目录的模型表可能还在加载（`OpenCodeClient.loadedModels`）。
    private func model(_ key: ModelKey?, in directory: String, _ client: OpenCodeClient) async throws -> OpenCodeModel? {
        if let key, let known = try await catalog(directory, client).models.first(where: { $0.key == key }) { return known }
        let loaded = try await client.loadedModels(directory: directory, timing: timing)
        guard let key else { return try await client.defaultModel(directory: directory) }
        return loaded.first { $0.key == key }
    }

    public func end(_ id: Session.ID) async throws {
        let (connection, _, sessionID) = try await live(id)
        try await interrupt(sessionID, connection)
        guard self.connection === connection, sessions[sessionID]?.online == true else { return }
        sessions[sessionID]?.online = false
        ended[sessionID] = Date()
        bridge.detach(bridgeID(sessionID, connection), reason: .closed(reason: "quit"))
    }

    public func open(
        in directory: URL, launchToken: String, name: String?, model: ModelKey?, thinking: ThinkingLevel?
    ) async throws -> Session.ID {
        let connection = try await ensureService()
        struct Create: Encodable { var location: OpenCodeLocation }
        let data = try await connection.client.call(
            "POST", "/api/session", body: Create(location: OpenCodeLocation(directory: directory.path(percentEncoded: false))))
        let info = try JSONDecoder().decode(OpenCodeData<OpenCodeSessionInfo>.self, from: data).data
        let sessionID = info.id
        do {
            try await attachBrief(to: sessionID, connection)
            let id = try await host(info, connection, launchToken: launchToken)
            return try await configure(opened: id, name: name, model: model, thinking: thinking, on: bridge)
        } catch {
            _ = try? await connection.client.call("DELETE", "/api/session/\(sessionID)")
            throw error
        }
    }

    public func resume(_ session: IndexedSession) async throws -> Session.ID {
        let connection = try await ensureService()
        let info: OpenCodeSessionInfo
        do {
            info = try await connection.client.get(OpenCodeData<OpenCodeSessionInfo>.self, "/api/session/\(session.id)").data
        } catch let error as OpenCodeAPIError where error.status == 404 {
            throw BridgeError.unknownSession(session.id)
        }
        try await attachBrief(to: info.id, connection)
        return try await host(info, connection, launchToken: nil)
    }

    /// 会话自己的指令条目（实验接口，2.2.7 实测）：存在会话里，下一步起交给模型；同一个键再放是替换，接着别处开的会话时也挂上。
    func attachBrief(to sessionID: String, _ connection: Connection) async throws {
        struct Entry: Encodable { var value: String }
        try await connection.client.call("PUT", "/api/experimental/session/\(sessionID)/instructions/entries/cuepad", body: Entry(value: brief.text))
    }

    private func host(_ info: OpenCodeSessionInfo, _ connection: Connection, launchToken: String?) async throws -> Session.ID {
        guard self.connection === connection else { throw BridgeError.sessionEnded }
        var tracked = track(info)
        tracked.online = true
        ended[info.id] = nil
        if let launchToken { tracked.launchToken = launchToken }
        sessions[info.id] = tracked
        try await catalog(info.location.directory, connection.client)
        publish(info.id)
        return bridgeID(info.id, connection)
    }

    /// 后台服务一启动就把库里所有“进行中”的对话当成被打断的接着跑，不看是不是别的进程正在跑（实测 2.4.1）：
    /// 大脑的对话在同一个库里，派活时才起服务就会撞上 Cue 正说着的那一轮。
    public func prepareForBrain() async throws { _ = try await ensureService() }

    func ensureService() async throws -> Connection {
        // 没接入时不跟登记文件（`start`）：先认已经在跑的，用户自己的服务不能算成 CuePad 起的、退出时停掉
        if connection == nil { refresh() }
        if connection == nil {
            try await launchService()
            refresh()
        }
        if let connection, connection.ready { return connection }
        let id = UUID()
        let timeout = Task { [weak self] in
            guard let timing = self?.timing, (try? await timing.sleep(AgentTimeouts.launch)) != nil else { return }
            self?.waiters.removeValue(forKey: id)?.resume(throwing: AgentRuntimeError.launchTimedOut(.opencode))
        }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters[id] = $0 }
        } onCancel: {
            Task { @MainActor [weak self] in self?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    /// CuePad 起的服务不读 `.claude/skills`：技能都在 `.agents/skills`（Claude Code 那边是链到它的链接），两处都读就是同一个技能读到两次、报重名。
    /// 交给会话的附件在工作目录外（`AttachmentFiles.directory`）：OpenCode 读工作目录外的路径要授权（`external_directory` 缺省是问），
    /// 经行内配置（`OPENCODE_CONFIG_CONTENT`，与用户的配置合并、优先级在项目配置之上）放行这一个目录。
    static func serviceEnvironment(attachments: URL) -> [String: String] {
        let allow = ["permission": ["external_directory": [attachments.path(percentEncoded: false) + "**": "allow"]]]
        let config = String(decoding: try! JSONSerialization.data(withJSONObject: allow, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        return ["OPENCODE_DISABLE_CLAUDE_CODE_SKILLS": "1", "OPENCODE_CONFIG_CONTENT": config]
    }

    /// `opencode service start`：起后台服务、写好登记文件才返回（实测约 0.2 秒）。服务自成一个会话（不在这条命令的进程组里，
    /// 超时结束整组碰不到它），标准输入输出指到 /dev/null（不握着这边的管道）：实测 2.0.25。
    private func launchService() async throws {
        guard let executable = await opencode() else { throw AgentRuntimeError.notInstalled(.opencode) }
        let locator = await locate()
        let environment = locator.environment(launching: executable, overrides: paths.launchEnvironment(of: .opencode).merging(Self.serviceEnvironment(attachments: store.files.directory)) { $1 })
        guard let result = await ChildProcess.run(executable, ["service", "start"], environment: environment, timeout: AgentTimeouts.launch, timing: timing, collect: false)
        else { throw AgentRuntimeError.launchTimedOut(.opencode) }
        guard result.status == 0 else { throw AgentRuntimeError.launchFailed(.opencode, String(localized: "OpenCode 服务启动失败（退出码 \(result.status)）")) }
        startedService = (executable, environment)
    }
}
#endif
