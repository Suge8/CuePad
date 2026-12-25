#if os(macOS)
import CueStore
import Foundation

extension AgentAsk {
    /// 作废回 `cancelled`（协议要求）。对方没给“只允许这一次”时，允许只能是 `allow_always`（对方记住，往后同样的请求不再问）：问题照实写成“总是允许”。
    static func permission(_ params: JSONValue, agent: AgentKind, dialect: any ACPDialect) -> AgentAsk {
        let options = params["options"]?.array ?? []
        let call = params["toolCall"] ?? [:]
        let tool = dialect.tool(call).name, title = call["title"]?.string
        let always = options.first { $0["kind"]?.string == "allow_always" }
        let allows: PermissionWording.Allows = options.contains { $0["kind"]?.string == "allow_once" } || always == nil ? .once : .alwaysOnly(said: always?["name"]?.string)
        let question = PermissionWording.question(
            agent, String(localized: "使用 \(ToolDetail.name(tool))"), [ToolDetail.target(call["rawInput"]), title == tool ? nil : title], promptID: nil, allows: allows)
        return AgentAsk(question: question, answer: { answer in
            let kinds = switch PermissionWording.decision(answer) {
            case .once: ["allow_once"]
            case .always: ["allow_always"]
            case .reject: ["reject_once", "reject_always"]
            case nil: [String]()
            }
            return selected(options, kinds).map(AgentReply.result)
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
