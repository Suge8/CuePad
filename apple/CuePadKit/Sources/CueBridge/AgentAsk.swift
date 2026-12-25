#if os(macOS)
import CueStore
import Foundation

/// Agent 问你的一次：题面、怎么收答案、作废时回什么。一次问几题的逐题问，都答完才一起回（`inOrder`）。
struct AgentAsk {
    var question: Question
    var answer: (AnswerValue) -> AgentReply?
    var withdrawn: JSONValue = .null

    /// 拿去给你看的那一份：每道题各有自己的号，答过的、换掉的题不会收错答案。
    func presented() -> AgentAsk {
        var ask = self
        ask.question.promptID = UUID().uuidString
        return ask
    }
}

enum AgentReply {
    case result(JSONValue)
    case next(AgentAsk)
}

extension AgentAsk {
    static func inOrder<Answer>(
        _ questions: [JSONValue], ask: @escaping (JSONValue) -> (question: Question, accept: (AnswerValue) -> Answer?),
        finish: @escaping ([Answer]) -> JSONValue, withdrawn: JSONValue = .null
    ) -> AgentAsk {
        func step(_ rest: ArraySlice<JSONValue>, _ answered: [Answer]) -> AgentAsk {
            let (question, accept) = ask(rest[rest.startIndex])
            return AgentAsk(question: question, answer: { answer in
                guard let accepted = accept(answer) else { return nil }
                let next = rest.dropFirst()
                return next.isEmpty ? .result(finish(answered + [accepted])) : .next(step(next, answered + [accepted]))
            }, withdrawn: withdrawn)
        }
        return step(questions[...], [])
    }

    private static func labels(_ question: JSONValue) -> [String] { (question["options"]?.array ?? []).compactMap { $0["label"]?.string } }

    private static func notes(_ question: JSONValue) -> [String] {
        (question["options"]?.array ?? []).compactMap { option in
            option["description"]?.string.flatMap { $0.isEmpty ? nil : "\(option["label"]?.string ?? "")：\($0)" }
        }
    }

    /// 各家的一道题都是 `{header, question, options[{label, description}], multiSelect}` 这个样子。
    /// 多选写成打字题，选项列在问题后面，答的字原样交回：点一下就交，选不了几个。
    static func form(_ asked: JSONValue, detail: String? = nil, allowsOther: Bool = true) -> Question {
        let title = Question.titled(asked["header"]?.string, asked["question"]?.string), labels = labels(asked), after = [detail].compactMap(\.self) + notes(asked)
        guard asked["multiSelect"]?.bool != true, !labels.isEmpty else {
            return Question(promptID: nil, kind: .text, text: text([labels.isEmpty ? title : "\(title)（\(labels.joined(separator: " / "))）"] + after))
        }
        return Question(promptID: nil, kind: .select, text: text([title] + after), options: labels, allowsOther: allowsOther)
    }

    /// 答案的字：点的选项，或自己写的；这道题不收的是 nil。
    static func written(_ answer: AnswerValue, to question: Question) -> String? {
        switch answer {
        case .option(let option) where question.options.contains(option): option
        case .text(let text) where question.acceptsText && !text.isEmpty: text
        default: nil
        }
    }

    private static func text(_ lines: [String]) -> String { String(lines.joined(separator: "\n").prefix(500)) }
}
#endif
