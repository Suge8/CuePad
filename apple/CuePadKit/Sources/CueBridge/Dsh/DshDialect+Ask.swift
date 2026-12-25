#if os(macOS)
import CueStore
import Foundation

extension DshDialect {
    func ask(_ method: String, _ params: JSONValue) -> AgentAsk? {
        guard method == "_cuepad/ask_user_question" else { return nil }
        let questions = (params["questions"]?.array ?? []).filter { $0["id"]?.string != nil && $0["question"]?.string?.isEmpty == false }
        guard !questions.isEmpty else { return nil }
        return .inOrder(questions, ask: { current in
            let id = current["id"] ?? .null
            let question = AgentAsk.form(current, detail: current["detail"]?.string)
            return (question, { answer in
                question.taking(answer).map { said in
                    var reply: [String: JSONValue] = ["id": id, "selected": .array(said.filter(question.options.contains).map(JSONValue.string))]
                    if let written = said.first(where: { !question.options.contains($0) }) { reply["custom"] = .string(written) }
                    return .object(reply)
                }
            })
        }, finish: { ["answers": .array($0)] }, withdrawn: ["cancelled": true])
    }
}
#endif
