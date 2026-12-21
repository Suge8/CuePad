#if os(macOS)
import CueStore
import Foundation

struct ACPAsk {
    var question: Question
    var answer: (AnswerValue) -> ACPReply?
    var withdrawn: JSONValue
}

enum ACPReply {
    case result(JSONValue)
    case next(ACPAsk)
}

extension ACPAsk {
    static func inOrder<Answer>(
        _ questions: [JSONValue], ask: @escaping (JSONValue) -> (question: Question, accept: (AnswerValue) -> Answer?),
        finish: @escaping ([Answer]) -> JSONValue, withdrawn: JSONValue
    ) -> ACPAsk {
        func step(_ rest: ArraySlice<JSONValue>, _ answered: [Answer]) -> ACPAsk {
            let (question, accept) = ask(rest[rest.startIndex])
            return ACPAsk(question: question, answer: { answer in
                guard let accepted = accept(answer) else { return nil }
                let next = rest.dropFirst()
                return next.isEmpty ? .result(finish(answered + [accepted])) : .next(step(next, answered + [accepted]))
            }, withdrawn: withdrawn)
        }
        return step(questions[...], [])
    }

    static func labels(_ question: JSONValue) -> [String] { (question["options"]?.array ?? []).compactMap { $0["label"]?.string } }

    static func notes(_ question: JSONValue) -> [String] {
        (question["options"]?.array ?? []).compactMap { option in
            option["description"]?.string.flatMap { $0.isEmpty ? nil : "\(option["label"]?.string ?? "")：\($0)" }
        }
    }

    static func text(_ lines: [String]) -> String { String(lines.joined(separator: "\n").prefix(500)) }

    /// 作废回 `cancelled`（协议要求）。对方没给“只允许这一次”时，允许只能是 `allow_always`（对方记住，往后同样的请求不再问）：问题照实写成“总是允许”。
    static func permission(_ params: JSONValue, agent: AgentKind, dialect: any ACPDialect) -> ACPAsk {
        let options = params["options"]?.array ?? []
        let call = params["toolCall"] ?? [:]
        let tool = dialect.tool(call).name, title = call["title"]?.string
        let always = options.first { $0["kind"]?.string == "allow_always" }
        let allows: PermissionWording.Allows = options.contains { $0["kind"]?.string == "allow_once" } || always == nil ? .once : .alwaysOnly(said: always?["name"]?.string)
        let question = PermissionWording.question(
            agent, String(localized: "使用 \(ToolDetail.name(tool))"), [ToolDetail.target(call["rawInput"]), title == tool ? nil : title], promptID: nil, allows: allows)
        return ACPAsk(question: question, answer: { answer in
            let kinds = switch PermissionWording.decision(answer) {
            case .once: ["allow_once"]
            case .always: ["allow_always"]
            case .reject: ["reject_once", "reject_always"]
            case nil: [String]()
            }
            return selected(options, kinds).map(ACPReply.result)
        }, withdrawn: ["outcome": ["outcome": "cancelled"]])
    }

    /// 替用户答允许：选“允许这一次”；`always` 时没有它就选“总是允许”。都没有时 nil。
    static func allowed(_ params: JSONValue, always: Bool) -> JSONValue? {
        selected(params["options"]?.array ?? [], always ? ["allow_once", "allow_always"] : ["allow_once"])
    }

    private static func selected(_ options: [JSONValue], _ kinds: [String]) -> JSONValue? {
        kinds.lazy.compactMap { kind in options.first { $0["kind"]?.string == kind }?["optionId"] }.first
            .map { ["outcome": ["outcome": "selected", "optionId": $0]] }
    }
}
#endif
