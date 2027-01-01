#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    static let longChat = "marathon"
    private static let longChatRounds = (args.longChatMessages ?? 600) / 2

    static func seedLongChat(_ store: CueStore, project: UUID?) async throws {
        _ = try await demoRecorder(store).update(
            sessionID: longChat, state: args.driveOpts.streamBefore == nil ? .settled : .tool, title: longChat, directory: longChat, projectID: project)
        let start = Date.now.addingTimeInterval(-Double(longChatRounds) * 240)
        let turns = (0..<longChatRounds).map { round in
            let asked = start.addingTimeInterval(Double(round) * 240)
            return ChatTurn(you: longChatPrompt(round), pi: longChatReply(round), tools: longChatTools(round), asked: asked, answered: asked.addingTimeInterval(60))
        }
        try await writeChat(longChat, turns, store: store)
        guard let before = args.driveOpts.streamBefore else { return }
        let you = ask(longChat, 0, at: .now)
        var round = RunningRound(asking: you, before: before)
        try await store.writeTranscript(SessionTranscript(
            sessionID: longChat, messages: [you] + round.takeOver(), recap: Recap(pendingPrompt: you.text, pendingTools: before == 0 ? nil : round.tools)))
        under = round
    }

    /// 先已有过程、在跑着的那一轮（`streamBefore`）：`stream` 接着它往下走
    private static var under: RunningRound?

    /// 追加的第几轮，你说的那句
    private static func ask(_ sessionID: String, _ round: Int, at: Date) -> ChatMessage {
        ChatMessage(sessionID: sessionID, entryID: "stream-u\(round)", seq: Int64(1_000_000 + round * 3), role: .user, text: longChatPrompt(round + 1), at: at)
    }

    /// 在跑的一轮：说完了的各拍自成一条，同读会话记录时（`HistoryCheckpoint.spoke`）
    struct RunningRound {
        /// 他问的那句：各拍跟着它在哪条会话、什么时候问的
        let you: ChatMessage
        private(set) var tools = ChatMessage.Tools()
        /// 说完了、还没写进库的
        private var over: [ChatMessage] = []

        init(asking you: ChatMessage, before count: Int) {
            self.you = you
            for item in DebugScene.runningItems(count) { go(item) }
        }

        mutating func go(_ item: ChatMessage.Tools.Item) {
            guard item.kind == .said else { return tools.record(item) }
            guard let beat = tools.say(.init(id: item.record ?? UUID(), text: item.target, at: item.at ?? .now)) else { return }
            over.append(ChatMessage(
                sessionID: you.sessionID, entryID: "beat/\(you.at.stored)/\(beat.earlier ?? 0)", seq: you.seq, role: .beat, text: "", at: .now, tools: beat, roundStartedAt: you.at))
        }

        mutating func takeOver() -> [ChatMessage] {
            defer { over = [] }
            return over
        }
    }

    /// 每一项的长短照真实库的中位数：一段话约 50 字，一条命令约 90 字，带调用编号、时刻与用时
    private static func runningItems(_ count: Int) -> [ChatMessage.Tools.Item] {
        (0..<count).map { step in
            var item = switch step % 6 {
            case 0: ChatMessage.Tools.Item(kind: .said, target: String(localized: "第 \(step) 步看完了：重连那条路径没有走新的时间戳，先把这处改掉再跑一遍，确认两边的先后一致。", table: "Demo"))
            case 1: ChatMessage.Tools.Item(kind: .read, target: "Packages/Scheduler/Sources/Queue/Module\(step % 40)/ReconnectPolicy+Step\(step).swift")
            case 2: ChatMessage.Tools.Item(kind: .edit, target: "Packages/Scheduler/Sources/Queue/Module\(step % 40)/ReconnectPolicy+Step\(step).swift", added: step % 90, removed: step % 17)
            default: ChatMessage.Tools.Item(kind: .command, target: "pnpm test -- --run reconnect/case\(step) --reporter=verbose --coverage 2>&1 | tail -40")
            }
            item.at = .now
            if item.kind == .said {
                item.record = ChatMessage.recordID(sessionID: longChat, entryID: "before-\(step)")
            } else {
                item.calls = ["toolu_01VqZk7before\(step)"]
                item.took = 3.25
            }
            return item
        }
    }

    static func runningStep(_ step: Int, _ round: String) -> ChatMessage.Tools.Item {
        let says = step % 4 == 0
        var item = ChatMessage.Tools.Item(kind: says ? .said : .command, target: says ? String(localized: "看一下第 \(step) 步的输出", table: "Demo") : "pnpm test -- --run case\(step)")
        if says { item.record = UUID() } else { item.calls = ["\(round)-\(step)"] }
        item.at = .now
        return item
    }

    static func streamIfAsked(_ store: CueStore) async {
        if args.driveOpts.stream { await stream(args.session ?? "homepage", store: store) }
    }

    static func stream(_ sessionID: String, rounds: Int = 100, store: CueStore) async {
        await running("追加对话") { try await appendRounds(sessionID, rounds: rounds, store: store) }
    }

    private static func appendRounds(_ sessionID: String, rounds: Int, store: CueStore) async throws {
        guard let session = try await store.sessionPage(SessionQuery(id: SessionState.recordID(sessionID: sessionID))).items.first?.state else { return }
        let recorder = demoRecorder(store, host: session.hostID, minInterval: .zero)
        func set(_ state: WorkState, detail: String? = nil, agents: [SubagentState]) async throws {
            _ = try await recorder.update(
                sessionID: sessionID, state: state, detail: detail, title: session.title, directory: session.folder, projectID: session.projectID, subagents: agents)
        }
        func write(_ messages: [ChatMessage], _ recap: Recap) async throws {
            try await store.writeTranscript(SessionTranscript(sessionID: sessionID, messages: messages, recap: recap))
        }
        let under = sessionID == longChat ? under : nil
        for round in 0..<(under == nil ? rounds : 1) {
            let you = under?.you ?? ask(sessionID, round, at: .now), seq = you.seq
            var running = under ?? RunningRound(asking: you, before: 0)
            if under == nil { try await write([you], Recap(pendingPrompt: you.text)) }
            for step in 0..<(under == nil ? 15 : 15 * rounds) {
                await Task.wait(for: .milliseconds(200))
                running.go(runningStep(step, "stream-\(round)"))
                try await write(running.takeOver(), Recap(pendingPrompt: you.text, pendingTools: running.tools))
                let helper = SubagentState(name: "helper-\(round)", role: String(localized: "工程师", table: "Demo"), phase: .known(.running), action: String(localized: "第 \(step) 步", table: "Demo"), startedAt: you.at)
                try await set(step % 2 == 0 ? .tool : .thinking, detail: step % 2 == 0 ? "bash · pnpm test case\(step)" : nil, agents: [helper])
            }
            let answer = ChatMessage(
                sessionID: sessionID, entryID: "stream-p\(round)", seq: seq + 1, role: .pi, text: longChatReply(round + 1), at: .now, tools: running.tools, roundStartedAt: you.at)
            try await write([answer], Recap(lastPrompt: you.text, lastReply: answer.text))
            let helper = SubagentState(name: "helper-\(round)", role: String(localized: "工程师", table: "Demo"), phase: .known(.running), action: String(localized: "收尾", table: "Demo"), startedAt: you.at)
            try await set(.delegating, agents: [helper])
            await Task.wait(for: .seconds(1))
            let returned = ChatMessage(
                sessionID: sessionID, entryID: "stream-m\(round)", seq: seq + 2, role: .machine,
                text: "<firecode_master_event>\nhelper-\(round) 交回：\(longChatReply(round))\n</firecode_master_event>", at: .now)
            try await write([returned], Recap(lastPrompt: you.text, lastReply: answer.text))
            try await set(.settled, agents: [SubagentState(name: "helper-\(round)", role: String(localized: "工程师", table: "Demo"), phase: .known(.done), startedAt: you.at, settledAt: .now)])
            await Task.wait(for: .seconds(1))
        }
    }

    private static func longChatTools(_ round: Int) -> ChatMessage.Tools {
        var tools = ChatMessage.Tools()
        for step in 0..<(4 + round % 9) {
            var item = switch step % 4 {
            case 0: ChatMessage.Tools.Item(kind: .said, target: String(localized: "看一下第 \(step) 步的输出", table: "Demo"))
            case 1: ChatMessage.Tools.Item(kind: .read, target: "Sources/Module\(round % 40)/File\(step).swift")
            case 2: ChatMessage.Tools.Item(kind: .edit, target: "Sources/Module\(round % 40)/File\(step).swift", added: step * 7, removed: step)
            default: ChatMessage.Tools.Item(kind: .command, target: "pnpm test -- --run case\(step)")
            }
            if item.kind != .said { item.calls = ["marathon-\(round)-\(step)"] }
            tools.record(item)
        }
        return tools
    }

    static func longChatPrompt(_ round: Int) -> String {
        guard round % 25 != 0, round != longChatRounds - 2 else {
            return String(localized: "第 \(round) 轮，我把日志贴过来：", table: "Demo") + "\n" + (1...30).map { String(localized: "[\($0)] worker-\($0 % 7) retry=\($0 % 3) 连接被对端重置，正在重连第 \($0) 次", table: "Demo") }.joined(separator: "\n")
        }
        return [String(localized: "继续", table: "Demo"), String(localized: "第 \(round) 轮：把上一步的结果整理成表格", table: "Demo"), String(localized: "这里为什么会慢？给我看一下热点代码", table: "Demo"), String(localized: "好，下一个", table: "Demo"), String(localized: "列一下还剩哪些没做", table: "Demo")][round % 5]
    }

    static func longChatReply(_ round: Int) -> String {
        let paragraph = String(localized: "第 \(round) 轮的回答。调度器在重连时会拿到新的时间戳，所以按加入时间排序会把重连的人排到最前；改成按首次加入时间排序之后，", table: "Demo")
            + String(localized: "重连不再改变顺序，压测里 p95 从 12ms 降到 9ms，内存基本不变。另外两条超时路径还没有用例覆盖，补上之后覆盖率能到 85% 左右。", table: "Demo")
        switch round % 6 {
        case 0: return String(localized: "好的，第 \(round) 轮做完了。", table: "Demo")
        case 1: return Array(repeating: paragraph, count: 5).joined(separator: "\n\n")
        case 2: return paragraph + "\n\n```swift\n" + (1...40).map { "let value\($0) = try await compute(\($0), retry: \($0 % 5))" }.joined(separator: "\n") + "\n```"
        case 3:
            return String(localized: "| 用例 | 结果 | 耗时 | 说明 |", table: "Demo") + "\n|:--|:--:|--:|:--|\n"
                + (1...8).map { String(localized: "| 用例 \($0) | \($0 % 3 == 0 ? String(localized: "失败", table: "Demo") : String(localized: "通过", table: "Demo")) | \($0 * 13) ms | 第 \(round) 轮的第 \($0) 个检查 |", table: "Demo") }.joined(separator: "\n")
        case 4: return (1...12).map { String(localized: "- 第 \($0) 项：", table: "Demo") + ($0 % 2 == 0 ? String(localized: "已完成", table: "Demo") : String(localized: "还差一点，等上游合并", table: "Demo")) }.joined(separator: "\n")
        default: return paragraph
        }
    }
}
#endif
