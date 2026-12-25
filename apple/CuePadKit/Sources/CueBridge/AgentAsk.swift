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
    static func form(_ asked: JSONValue, detail: String? = nil, allowsOther: Bool = true) -> Question {
        let labels = labels(asked)
        let text = text([Question.titled(asked["header"]?.string, asked["question"]?.string)] + [detail].compactMap(\.self) + notes(asked))
        if labels.isEmpty { return Question(promptID: nil, kind: .text, text: text) }
        return Question(
            promptID: nil, kind: .select, text: text, options: labels, allowsOther: allowsOther, multiple: asked["multiSelect"]?.bool == true)
    }

    private static func text(_ lines: [String]) -> String { String(lines.joined(separator: "\n").prefix(500)) }
}

extension Question {
    /// 这个答案说的几样：点的一项、选的几项、自己写的一句；这道题不收的是 nil。
    func taking(_ answer: AnswerValue) -> [String]? {
        switch answer {
        case .option(let option) where options.contains(option): [option]
        case .options(let several) where multiple == true && !several.isEmpty && (acceptsText || several.allSatisfy(options.contains)): several
        case .text(let text) where acceptsText && !text.isEmpty: [text]
        default: nil
        }
    }
}
#endif
