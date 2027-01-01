import CueStore
import Foundation
@testable import CuePad

/// 自造的一条对话：每一段都认得出是第几轮第几段，长短不一
struct Talk {
    static let session = "atlas"
    private(set) var messages: [ChatMessage] = []
    private var at = Date.now.addingTimeInterval(-86_400)

    /// `passages`：第几轮答几段
    init(rounds: Int, passages: (Int) -> Int = { 2 + $0 * 5 % 9 }) {
        for round in 1...rounds { ask(round, passages: passages(round)) }
    }

    /// 第几轮：他问一句，它答几段。`begins`：问的、答的各起不起新的一段
    mutating func ask(_ round: Int, passages: Int, begins: (you: Bool?, reply: Bool?) = (nil, nil)) {
        you("第\(round)问", begins: begins.you)
        reply(Self.passages("第\(round)轮", passages), begins: begins.reply)
    }

    /// `begins`：新的一段从不从它起。不给就随它的编号，五条里碰上一条
    @discardableResult mutating func you(_ text: String, begins: Bool? = nil) -> ChatMessage { add(.user, text, begins) }
    @discardableResult mutating func reply(_ text: String, begins: Bool? = nil) -> ChatMessage { add(.pi, text, begins) }

    private mutating func add(_ role: ChatRole, _ text: String, _ begins: Bool?) -> ChatMessage {
        at += 60
        // 隔着十个编：在跑的那一轮落成的回答排在它问的那句后面
        let message = ChatMessage(
            sessionID: Self.session, entryID: Self.entry("\(messages.count)", begins: begins), seq: Int64(messages.count * 10), role: role, text: text, at: at)
        messages.append(message)
        return message
    }

    /// 段从哪条起只看它的编号：换着编号试，直到合意
    static func entry(_ name: String, begins: Bool?) -> String {
        (0...).lazy.map { "\(name)/\($0)" }.first {
            begins == nil || ChatRun.begins(ChatMessage.recordID(sessionID: Self.session, entryID: $0), size: Conversation.segment) == begins
        }!
    }

    static func passages(_ name: String, _ count: Int) -> String {
        ((0..<count).map { "\(name)第\($0 + 1)段。" + filler($0 + 1 + count) } + ["\(name)说完了"]).joined(separator: "\n\n")
    }

    static func filler(_ seed: Int, _ length: Int? = nil) -> String { String(repeating: "这里写几句话占地方，", count: length ?? 1 + seed * 5 % 7) }
}

/// 它正做着的一轮：说一段，做几步
typealias Round = DebugScene.RunningRound

extension Round {
    /// 问了 `you` 以后已经说了 `beats` 段，段与段之间各做 `steps` 步。`length`：每段几句，不给就长短不一
    init(_ you: ChatMessage, beats: Int, steps: Int = 3, length: Int? = nil) {
        self.init(asking: you, before: 0)
        for beat in 1...beats { says(beat, steps: beat < beats ? steps : 0, length: length) }
    }

    mutating func says(_ beat: Int, steps: Int = 0, length: Int? = nil) { says("第\(beat)拍。" + Talk.filler(beat, length), steps: steps) }

    mutating func says(_ text: String, steps: Int = 0) {
        let entry = entry(text), at = (tools.items.last?.at ?? you.at).addingTimeInterval(1)
        var said = ChatMessage.Tools.Item(kind: .said, target: text)
        (said.at, said.record) = (at, ChatMessage.recordID(sessionID: you.sessionID, entryID: entry))
        go(said)
        for step in 0..<steps {
            var item = ChatMessage.Tools.Item(kind: .command, target: "swift test --filter \(step)")
            (item.at, item.calls, item.took) = (at, ["\(entry)/\(step)"], 1)
            go(item)
        }
    }

    /// 做了一步，带着 `lines` 行输出
    mutating func does(_ name: String, lines: Int) {
        var item = ChatMessage.Tools.Item(kind: .command, target: name)
        (item.at, item.calls, item.took) = ((tools.items.last?.at ?? you.at).addingTimeInterval(1), ["\(you.seq)/\(name)"], 1)
        item.detail = ToolCallDetail(output: (1...lines).map { "输出第\($0)行" }.joined(separator: "\n"))
        go(item)
    }

    /// 落成的回答：最后说的那段就是它，编号不变
    var answer: ChatMessage {
        var tools = tools
        let last = tools.items.removeLast()
        return ChatMessage(
            sessionID: you.sessionID, entryID: entry(last.target), seq: you.seq + 5, role: .pi, text: last.target, at: last.at!, tools: tools, roundStartedAt: you.at)
    }

    /// 这一轮的各段都不另起一段对话
    private func entry(_ text: String) -> String { Talk.entry("\(you.seq)/\(text.prefix(6))", begins: false) }
}
