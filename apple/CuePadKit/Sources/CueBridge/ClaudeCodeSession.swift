#if os(macOS)
import CueStore
import CueText
import Darwin
import Foundation

enum ClaudeCode {
    /// 模型的提供方写成 Agent 自己：Claude Code 的模型名（`opus`、`sonnet`）在它自己的命名空间里
    static let provider = AgentKind.claudeCode.modelProvider!

    static func failure(code: String, status: Int? = nil, details: String? = nil, message: String?) -> String {
        let body: JSONValue = ["error": ["type": .string(code), "message": message.map(JSONValue.string) ?? .null]]
        return [status.map(String.init), details, String(decoding: body.data, as: UTF8.self)].compactMap { $0 }.joined(separator: " ")
    }

    static func model(_ id: String, name: String? = nil, levels: [ThinkingLevel] = [], resolved: String? = nil) -> ModelOption {
        ModelOption(key: ModelKey(provider: provider, id: id), name: name ?? id, thinkingLevels: levels, account: AgentKind.claudeCode.quotaAccount, resolved: resolved)
    }

    /// 去掉 `default` 那项（"Default (recommended)"）：它解析到的是推荐的模型，不一定是配置的，名字也不说是哪个模型；
    /// 按解析出的 id 认回模型时（探测的默认、托管会话报的模型）落到同一个模型的别名上（`sonnet` 排在完整 id 前面）。
    static func models(in info: JSONValue) -> [ModelOption] {
        (info["models"]?.array ?? []).compactMap { model in
            guard let value = model["value"]?.string, value != "default" else { return nil }
            let levels = model["supportedEffortLevels"]?.array?.compactMap { $0.string.flatMap(ThinkingLevel.init(rawValue:)) } ?? []
            return self.model(value, name: model["displayName"]?.string, levels: levels, resolved: model["resolvedModel"]?.string)
        }
    }

    /// Claude Code 的强度档（`--effort`、`effortLevel`）：没有关掉思考的档，更低的夹到 low。
    static let efforts: [ThinkingLevel] = [.low, .medium, .high, .xhigh, .max]

    static func effort(_ level: ThinkingLevel) -> String { level.clamped(to: efforts).rawValue }

    /// 目录名超过 200 个字时 Claude Code 截到 200、接上原路径的哈希（2.1.332 实测），免得两个长路径撞名。
    static func sessionFile(home: URL, cwd: URL, sessionID: String) -> URL {
        let path = realPath(cwd).utf16
        var encoded = String(decoding: path.map { unit -> UInt16 in
            (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) ? unit : 0x2D
        }, as: UTF16.self)
        if encoded.count > 200 {
            let hash = path.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) }
            encoded = "\(encoded.prefix(200))-\(String(hash.magnitude, radix: 36))"
        }
        return home.appending(path: "projects/\(encoded)/\(sessionID).jsonl")
    }

    /// Claude Code 记的工作目录是解析过符号链接的真实路径（/tmp 是 /private/tmp）。`URL.resolvingSymlinksInPath` 会去掉 /private，不用它。
    static func realPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// 一次等你回答（托管进程的 `can_use_tool`）：Claude Code 要用一个工具，或问你几个问题（`AskUserQuestion`：答案就是放行时改写的输入里的 `answers`）。
extension AgentAsk {
    static func claude(tool: String, input: JSONValue) -> AgentAsk {
        let questions = tool == "AskUserQuestion" ? (input["questions"]?.array ?? []).filter { $0["question"]?.string?.isEmpty == false } : []
        guard !questions.isEmpty else {
            let question = PermissionWording.question(
                .claudeCode, String(localized: "使用 \(ToolDetail.name(tool))"), [ToolDetail.target(input), input["description"]?.string], promptID: nil)
            return AgentAsk(question: question, answer: { answer in
                switch answer {
                case .confirmed(true): .result(["behavior": "allow", "updatedInput": input])
                case .confirmed(false): .result(["behavior": "deny", "message": .string(PermissionWording.denied)])
                default: nil
                }
            })
        }
        return .inOrder(questions, ask: { current in
            // Claude Code 的每道选择题都有"自己填"（Type something）
            let question = form(current)
            // 几项写成一串、逗号隔开：它的 `answers` 是「问题原文 → 一句字」，多选的说明就是这么写的
            return (question, { question.taking($0).map { (current["question"]?.string ?? "", $0.joined(separator: ", ")) } })
        }, finish: { answers in
            var updated = input.object ?? [:]
            updated["answers"] = .object(Dictionary(answers, uniquingKeysWith: { $1 }).mapValues(JSONValue.string))
            return ["behavior": "allow", "updatedInput": .object(updated)]
        })
    }
}
#endif
