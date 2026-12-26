#if os(macOS)
import CueStore
import Foundation

extension OpenCodeRuntime {
    func apply(_ event: OpenCodeEvent, _ connection: Connection) async {
        let data = event.data
        switch event.type {
        case "model.updated", "command.updated":
            guard let directory = event.location?.directory, catalogs[directory] != nil || sessions.values.contains(where: { $0.directory == directory })
            else { return }
            _ = try? await catalog(directory, connection.client, reload: true)
            for (id, tracked) in sessions where tracked.directory == directory { publish(id) }
            return
        case "permission.asked":
            guard let sessionID = data.sessionID, let id = data.id else { return }
            let permission = OpenCodePermission(id: id, sessionID: sessionID, action: data.action ?? "", resources: data.resources ?? [])
            // CuePad 命令行里不用批准的命令（`SessionBrief.preapproves`）：命令是这条权限要的资源，连着几条时各是一项
            if permission.action == "shell", !permission.resources.isEmpty, let directory = sessions[topLevel(sessionID)]?.directory,
               permission.resources.allSatisfy({ brief.preapproves($0, writable: SessionBrief.writable(in: URL(filePath: directory, directoryHint: .isDirectory))) }),
               (try? await reply("once", to: id, in: sessionID, connection)) != nil { return }
            let question = Self.question(permission)
            await change(topLevel(sessionID), connection, activeAt: event.at) { $0.facts.questions.append(question) }
            return
        case "permission.replied":
            guard let sessionID = data.sessionID, let id = data.requestID else { return }
            await change(topLevel(sessionID), connection) { $0.facts.questions.removeAll { $0.promptID == Self.prompt(.permission, sessionID, id) } }
            return
        case "form.created":
            guard let form = data.form else { return }
            await change(topLevel(form.sessionID), connection, activeAt: event.at) { $0.facts.questions.append(Self.question(form, at: 0)) }
            return
        case "form.replied", "form.cancelled":
            guard let sessionID = data.sessionID, let id = data.id else { return }
            await change(topLevel(sessionID), connection) { $0.close(form: id, of: sessionID) }
            return
        default: break
        }
        guard event.type.hasPrefix("session."), let sessionID = data.sessionID else { return }
        if let parent = data.parentID ?? parents[sessionID] { return child(sessionID, of: parent, event) }
        switch event.type {
        case "session.deleted":
            guard let tracked = sessions.removeValue(forKey: sessionID) else { return }
            if tracked.online { bridge.detach(bridgeID(sessionID, connection), reason: .closed(reason: "deleted")) }
            await dropIndex([sessionID])
        case "session.renamed":
            await change(sessionID, connection) { $0.info.title = data.title }
        case "session.model.selected":
            await change(sessionID, connection) { $0.info.model = data.model }
        case "session.inbox.enqueued":
            await change(sessionID, connection, activeAt: event.at) {
                if $0.firstMessage == nil { $0.firstMessage = data.item?.payload?.text }
            }
        case "session.inbox.delivered":
            enqueueIngest(sessionID, urgent: true)
        case "session.step.started", "session.reasoning.started":
            // 没给会话选过模型时它用配置里的默认模型：每一步都带着实际用的那个
            await change(sessionID, connection) {
                $0.facts.work(.thinking)
                if let model = data.model { $0.info.model = model }
            }
        case "session.compaction.started":
            await change(sessionID, connection, activeAt: event.at) { $0.facts.compacting = true }
        case "session.compaction.ended", "session.compaction.failed":
            await change(sessionID, connection) {
                $0.facts.compacting = false
                if event.type == "session.compaction.ended" { $0.context?.tokens = nil }
            }
        default:
            break
        }
        await turn(event, of: sessionID, connection)
        if Self.transcriptChanges.contains(event.type) { enqueueIngest(sessionID, urgent: true) }
    }

    private static let transcriptChanges: Set = [
        "session.step.ended", "session.compaction.ended", "session.compaction.failed",
        "session.execution.succeeded", "session.execution.failed", "session.execution.interrupted",
    ]

    private func turn(_ event: OpenCodeEvent, of sessionID: String, _ connection: Connection) async {
        if event.type == "session.execution.started" { await change(sessionID, connection, activeAt: event.at, publishing: false) { _ in } }
        guard var tracked = sessions[sessionID] else { return }
        let id = bridgeID(sessionID, connection)
        let events = tracked.parser.apply(event, models: catalogs[tracked.directory]?.models ?? [])
        var changed = false
        for turn in events {
            switch turn {
            case .speaking(let draft):
                if tracked.online { bridge.setDraft(id, draft) }
            case .context(let used, let window, _):
                tracked.context = window.map { ContextUsage(tokens: used, window: $0) }
                changed = true
            case .turnFinished:
                let questions = Self.dropping(tracked.facts.questions, askedBy: sessionID)
                changed = tracked.turns.apply(turn) || changed
                tracked.facts.questions = questions
            default:
                changed = tracked.turns.apply(turn, at: event.at) || changed
            }
        }
        sessions[sessionID] = tracked
        if changed { publish(sessionID) }
    }

    func change(
        _ sessionID: String, _ connection: Connection, activeAt: Date? = nil, publishing: Bool = true, _ body: (inout Tracked) -> Void
    ) async {
        guard var tracked = sessions[sessionID] else { return }
        body(&tracked)
        if let activeAt, !tracked.online, revives(sessionID, at: activeAt) {
            tracked.online = true
            ended[sessionID] = nil
        }
        sessions[sessionID] = tracked
        if tracked.online, catalogs[tracked.directory] == nil { _ = try? await catalog(tracked.directory, connection.client) }
        if publishing { publish(sessionID) }
    }

    func child(_ sessionID: String, of parent: String, _ event: OpenCodeEvent) {
        guard sessions[parent] != nil else { return }
        parents[sessionID] = parent
        guard !event.type.hasPrefix("session.text.") else { return }
        let data = event.data
        let now = Date()
        let turn = childTurns[sessionID, default: OpenCodeTurn()].apply(event, models: []).filter(\.changesFacts)
        if turn.contains(.turnFinished) {
            childTurns[sessionID] = nil
            if let tracked = sessions[parent] { tracked.facts.questions = Self.dropping(tracked.facts.questions, askedBy: sessionID) }
        }
        guard event.type == "session.created" || !turn.isEmpty else { return }
        subagent(sessionID, of: parent) { agent in
            if event.type == "session.created" {
                agent.name = data.title ?? ""
                agent.role = data.agent ?? ""
                agent.startedAt = now
            }
            for turn in turn {
                switch turn {
                case .turnStarted:
                    agent.phase = .known(.running)
                    agent.settledAt = nil
                case .tool(_, let name, let arguments):
                    agent.action = ToolDetail.line(name, JSONValue.parse(Data(arguments.utf8)))
                case .failed(let text):
                    agent.phase = .known(.failed)
                    agent.action = text
                    agent.settledAt = now
                case .turnFinished where agent.phase == .known(.running):
                    agent.phase = .known(event.type == "session.execution.interrupted" ? .interrupted : .done)
                    agent.action = ""
                    agent.settledAt = now
                default: break
                }
            }
        }
        publish(parent)
    }

    func subagent(_ id: String, of parent: String, _ body: (inout SubagentState) -> Void) {
        guard let tracked = sessions[parent] else { return }
        let now = Date()
        if !tracked.facts.subagents.contains(where: { $0.id == id }) { tracked.facts.startSubagent(id, name: "", role: "", at: now) }
        tracked.facts.updateSubagent(id, at: now, body)
        tracked.facts.inFlight = Set(tracked.facts.subagents.filter { $0.state.phase == .known(.running) }.map(\.id))
    }

    func topLevel(_ sessionID: String) -> String { parents[sessionID] ?? sessionID }

    enum PromptKind: String { case permission, form }

    /// 每道题各有自己的号（`step` 是表单里的第几题），上一题的答案晚到不会答给下一题。
    static func prompt(_ kind: PromptKind, _ sessionID: String, _ id: String, step: Int = 0) -> String { "\(kind.rawValue):\(sessionID)/\(id)/\(step)" }

    static func parse(_ promptID: String) -> (kind: PromptKind, sessionID: String, id: String, step: Int)? {
        let parts = promptID.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let kind = PromptKind(rawValue: String(parts[0])) else { return nil }
        let rest = parts[1].split(separator: "/")
        guard rest.count == 3, let step = Int(rest[2]) else { return nil }
        return (kind, String(rest[0]), String(rest[1]), step)
    }

    /// 问的那条会话这一轮结束，它问的就作废：被停下时服务不为没答的权限另报一次（2.4.1 实测）。主会话的一轮先结束时，子代理问的还等着。
    private static func dropping(_ questions: [Question], askedBy sessionID: String) -> [Question] {
        questions.filter { $0.promptID.flatMap(parse)?.sessionID != sessionID }
    }

    static func question(_ permission: OpenCodePermission) -> Question {
        PermissionWording.question(
            .opencode, String(localized: "使用 \(permission.action)"), permission.resources, promptID: prompt(.permission, permission.sessionID, permission.id),
            allows: .both)
    }

    static func question(_ form: OpenCodeForm, at step: Int) -> Question {
        guard form.fields.indices.contains(step) else { return Question(promptID: nil, kind: .unknown("form"), text: form.title ?? "") }
        let field = form.fields[step], id = prompt(.form, form.sessionID, form.id, step: step)
        let text = Question.asked(field.title, field.description)
        var question = switch field.type {
        case "string" where field.options?.isEmpty == false, "multiselect":
            Question(
                promptID: id, kind: .select, text: text, options: (field.options ?? []).map(\.label),
                notes: Dictionary((field.options ?? []).compactMap { option in option.description.flatMap { $0.isEmpty ? nil : (option.label, $0) } }, uniquingKeysWith: { first, _ in first }),
                allowsOther: field.custom == true, multiple: field.type == "multiselect")
        case "string": Question(promptID: id, kind: .text, text: text)
        case "boolean": Question(promptID: id, kind: .confirm, text: text)
        default: Question(promptID: nil, kind: .unknown(field.type), text: text)
        }
        question.place = Question.Place(step + 1, of: form.fields.count)
        return question
    }
}

extension OpenCodeRuntime.Tracked {
    /// 这张表单收起：不论问到第几题。
    mutating func close(form id: String, of sessionID: String) {
        facts.questions.removeAll { question in
            question.promptID.flatMap(OpenCodeRuntime.parse).map { $0.kind == .form && $0.sessionID == sessionID && $0.id == id } == true
        }
        answered[id] = nil
    }
}
#endif
