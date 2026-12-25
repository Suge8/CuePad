#if os(macOS)
import CueStore
import CueText
import Foundation

extension CodexRuntime {
    func request(_ method: String, _ params: JSONValue, id: JSONValue, on rpc: CodexRPC, in session: Tracked) -> Bool {
        guard params["threadId"]?.string == session.threadID else { return false }
        let accept: JSONValue = ["decision": "accept"], decline: JSONValue = ["decision": "decline"]
        switch method {
        case "item/tool/requestUserInput":
            return userInput(params, id: id, on: rpc, in: session)
        case "item/commandExecution/requestApproval":
            if preapproves(params, in: session) {
                rpc.respond(to: id, result: accept)
                return true
            }
            let actions = (params["commandActions"]?.array ?? []).compactMap { $0["command"]?.string }
            let command = actions.isEmpty ? params["command"]?.string : actions.joined(separator: "\n")
            ask(session, String(localized: "运行命令"), [command, params["reason"]?.string], allow: accept, deny: decline, id: id, on: rpc)
        case "item/fileChange/requestApproval":
            ask(session, String(localized: "使用 \("apply_patch")"), [params["reason"]?.string], allow: accept, deny: decline, id: id, on: rpc)
        case "mcpServer/elicitation/request" where params["_meta"]?["codex_approval_kind"]?.string == "mcp_tool_call":
            let tool = ToolDetail.name("mcp__\(params["serverName"]?.string ?? "")__\(params["_meta"]?["tool_name"]?.string ?? "")")
            let allow: JSONValue = ["action": "accept", "content": .null, "_meta": .null], deny: JSONValue = ["action": "decline", "content": .null, "_meta": .null]
            ask(session, String(localized: "使用 \(tool)"), [], allow: allow, deny: deny, id: id, on: rpc)
        default:
            return false
        }
        return true
    }

    /// CuePad 命令行里不用批准的命令（`SessionBrief.preapproves`；沙箱挡着它连 CuePad，Codex 要越出沙箱跑）。Codex 没有不落进用户配置的放行规则，就在这里替你答。
    /// 命令认 `commandActions`：Codex 拆出的几步里只要有一步它不认得（cuepad 就是），就只报一项 `unknown`，内容是 shell 要跑的那段原文
    /// （`zsh -lc` 后面那段；codex-rs 的 `parse_command`）。`command` 是整个 argv 用 shlex 拼回的，引号被改写过，比不了脚本；
    /// 只拿它的开头认解释器（`<shell> -lc|-c <脚本>`，`Shell::derive_exec_args`）：模型能自己挑 shell（exec_command 的 `shell`），
    /// PowerShell 把弯引号也当引号，同一段字按它读会多跑命令，所以只认 zsh、bash、sh。
    private func preapproves(_ params: JSONValue, in session: Tracked) -> Bool {
        guard params["kind"]?.string ?? "command" == "command", let actions = params["commandActions"]?.array, actions.count == 1,
            actions[0]["type"]?.string == "unknown", let script = actions[0]["command"]?.string,
            let argv = params["command"]?.string?.split(separator: " ", maxSplits: 2), argv.count == 3,
            ["zsh", "bash", "sh"].contains(URL(filePath: String(argv[0])).lastPathComponent), ["-c", "-lc"].contains(argv[1])
        else { return false }
        return brief.preapproves(script, writable: session.writable)
    }

    /// 沙箱里不经批准就能写的目录（`thread/start`、`thread/resume` 回的 `sandbox`）：工作区写权限下是工作目录、配置加的 `writableRoots` 与临时目录；
    /// 只读时没有；不设沙箱（`dangerFullAccess`、`externalSandbox`）时哪里都能写。
    static func writable(_ opened: JSONValue) -> [URL] {
        let sandbox = opened["sandbox"]
        switch sandbox?["type"]?.string {
        case "readOnly":
            return []
        case "workspaceWrite":
            let roots = (sandbox?["writableRoots"]?.array ?? []).compactMap { $0.string.map { URL(filePath: $0, directoryHint: .isDirectory) } }
            guard let cwd = opened["cwd"]?.string else { return [URL(filePath: "/")] }
            return SessionBrief.writable(in: URL(filePath: cwd, directoryHint: .isDirectory)) + roots
        default:
            return [URL(filePath: "/")]
        }
    }

    private func ask(_ session: Tracked, _ action: String, _ details: [String?], allow: JSONValue, deny: JSONValue, id: JSONValue, on rpc: CodexRPC) {
        queue(AgentAsk(question: PermissionWording.question(.codex, action, details, promptID: nil), answer: { answer in
            guard case .confirmed(let allowed) = answer else { return nil }
            return .result(allowed ? allow : deny)
        }), id: id, on: rpc, in: session)
    }

    /// 要填密码、密钥的（`isSecret`）不在 CuePad 里答：答案会随会话落库、同步。
    private func userInput(_ params: JSONValue, id: JSONValue, on rpc: CodexRPC, in session: Tracked) -> Bool {
        let questions = (params["questions"]?.array ?? []).filter { $0["id"]?.string != nil && $0["question"]?.string?.isEmpty == false }
        guard !questions.isEmpty, !questions.contains(where: { $0["isSecret"]?.bool == true }) else {
            session.turns.facts.questions.append(AgentAsk.form(questions.first ?? [:]))
            publish(session)
            return false
        }
        queue(.inOrder(questions, ask: { current in
            let question = AgentAsk.form(current, allowsOther: current["isOther"]?.bool == true)
            return (question, { AgentAsk.written($0, to: question).map { (current["id"]?.string ?? "", $0) } })
        }, finish: { answers in
            ["answers": .object(Dictionary(answers, uniquingKeysWith: { $1 }).mapValues { ["answers": [.string($0)]] })]
        }), id: id, on: rpc, in: session)
        return true
    }

    private func queue(_ ask: AgentAsk, id: JSONValue, on rpc: CodexRPC, in session: Tracked) {
        let ask = ask.presented()
        session.replies[ask.question.promptID!] = (rpc, id, ask)
        session.turns.facts.questions.append(ask.question)
        publish(session)
    }

    /// Codex 自己收回了这条请求（`serverRequest/resolved`：别处答了、这一轮停了）：它从队里拿掉，后面的顶上来。
    func resolved(_ request: JSONValue?, in session: Tracked) {
        guard let promptID = session.replies.first(where: { $0.value.request == request })?.key else { return }
        session.replies[promptID] = nil
        session.turns.facts.questions.removeAll { $0.promptID == promptID }
    }

    /// `request_user_input_async` 一次可以问几个，标题就是完整的问题；Codex 的界面总给自由作答，所以只有一个时也能自己填。
    static func asyncQuestion(_ questions: JSONValue?) -> Question? {
        let questions = (questions?.array ?? []).compactMap { question -> (title: String, options: [String])? in
            guard let title = question["title"]?.string, !title.isEmpty else { return nil }
            return (title, (question["options"]?.array ?? []).compactMap(\.string))
        }
        guard let first = questions.first else { return nil }
        guard questions.count > 1 else {
            return Question(
                promptID: UUID().uuidString, kind: first.options.isEmpty ? .text : .select, text: String(first.title.prefix(500)),
                options: first.options, allowsOther: !first.options.isEmpty)
        }
        let text = questions.map { $0.options.isEmpty ? $0.title : "\($0.title)（\($0.options.joined(separator: " / "))）" }.joined(separator: "\n")
        return Question(promptID: UUID().uuidString, kind: .text, text: String(text.prefix(500)))
    }

    public func answer(_ answer: AnswerValue, to promptID: String, in id: Session.ID) async throws {
        guard let session = tracked[id], let question = session.turns.facts.question else { throw BridgeError.rejected("no_prompt") }
        guard question.promptID == promptID else { throw BridgeError.rejected("stale_prompt") }
        guard let reply = session.replies[promptID] else {
            let text: String
            switch answer {
            case .option(let option) where question.options.contains(option): text = option
            case .text(let written) where question.acceptsText: text = written
            default: throw BridgeError.rejected("bad_answer")
            }
            try await deliver(CodexRPC.input(text: text, images: []), clientID: CodexHistory.clientID(for: nil), opener: nil, to: session)
            session.turns.facts.standingQuestion = nil
            return publish(session)
        }
        switch reply.ask.answer(answer) {
        case nil: throw BridgeError.rejected("bad_answer")
        case .next(let next):
            // 同一次提问的下一题留在原来的位置，不排到别的批准后面
            let next = next.presented()
            session.replies[promptID] = nil
            session.replies[next.question.promptID!] = (reply.rpc, reply.request, next)
            session.turns.facts.questions = session.turns.facts.questions.map { $0.promptID == promptID ? next.question : $0 }
        case .result(let result):
            reply.rpc.respond(to: reply.request, result: result)
            session.replies[promptID] = nil
            session.turns.facts.questions.removeAll { $0.promptID == promptID }
        }
        publish(session)
    }
}
#endif
