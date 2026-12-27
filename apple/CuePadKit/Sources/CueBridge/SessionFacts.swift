#if os(macOS)
import CueStore
import CueText
import Foundation

struct SessionFacts {
    var running = false
    var activity: WorkState = .thinking
    var activityDetail: String?
    var questions: [Question] = []
    /// 不挡着这一轮的提问（Codex 的 `request_user_input_async`）：Agent 问完照常做事或歇下，你说了下一句（答案就是这句话）才收起，
    /// 这一轮结束不作废；在等它时也算等你回答
    var standingQuestion: Question?
    var failure: String?
    var inFlight: Set<String> = []
    private(set) var turnStartedAt: Date?
    var turnOpener: TurnOpener?
    /// 在办的斜杠命令，模型还没干活（`Session.command`）
    var command: TurnOpener?
    /// 交出了、它还没回话的（`Session.handed`）
    var handed: TurnOpener?
    private(set) var subagents: [(id: String, state: SubagentState)] = []
    /// 歇着时交出、Agent 自己就办完的斜杠命令（压缩）不是新的一轮：办完回到同一个粗状态时，计时也回到那时的起点，还是原来那次"做完了"，
    /// 不提示、不算又停下一次（Pi 在桥扩展的 `beforeCompaction`）
    private var resting: (phase: Int, since: Date, busySince: Date?)?

    mutating func startTurn(at start: Date) {
        turnStartedAt = start
        running = true
        work(.thinking)
        failure = nil
    }

    mutating func endTurn(failure: String? = nil) {
        running = false
        work(.thinking)
        questions = []
        self.failure = failure
    }

    mutating func work(_ activity: WorkState, detail: String? = nil) {
        self.activity = activity
        activityDetail = detail
    }

    /// 压缩是这一轮里在做的一件事，不另记开关：压到一半被一句话打断时 Codex 不报压完，一轮收尾它就跟着没了。
    mutating func compact(_ compacting: Bool) {
        if compacting { work(.compacting) } else if activity == .compacting { work(.thinking) }
    }

    mutating func startSubagent(_ id: String, name: String, role: String, at now: Date) {
        subagents.append((id, SubagentState(name: name.isEmpty ? role : name, role: role, phase: .known(.running), startedAt: now, progressAt: now)))
    }

    mutating func runSubagent(_ id: String, name: String, role: String, at now: Date) {
        guard subagents.contains(where: { $0.id == id }) else { return startSubagent(id, name: name, role: role, at: now) }
        updateSubagent(id, at: now) { agent in
            (agent.phase, agent.action, agent.startedAt, agent.settledAt) = (.known(.running), "", now, nil)
        }
    }

    /// 不在名册里的不管（如压缩上下文也会报一个没有开始的子代理）；改出了变化就是它在 `now` 有进展。
    mutating func updateSubagent(_ id: String, at now: Date, _ change: (inout SubagentState) -> Void) {
        guard let index = subagents.lastIndex(where: { $0.id == id }) else { return }
        let before = subagents[index].state
        change(&subagents[index].state)
        if subagents[index].state != before { subagents[index].state.progressAt = now }
    }

    mutating func settleSubagent(_ id: String, _ phase: SubagentPhase, summary: String?, at now: Date) {
        updateSubagent(id, at: now) { agent in
            agent.phase = .known(phase)
            agent.action = summary.flatMap(\.firstLine).map { $0.clipped(ToolDetail.limit) } ?? ""
            agent.settledAt = now
        }
    }

    var state: (state: WorkState, detail: String?) {
        if let question { return (.waitingForUser, ToolDetail.singleLine(question.text).clipped(ToolDetail.limit)) }
        if running { return (activity, activityDetail) }
        if !inFlight.isEmpty { return (.delegating, nil) }
        if let failure { return (.error, ErrorSummary(failure).line) }
        return (.settled, nil)
    }

    private static let questionLimit = 500

    var question: Question? {
        guard var question = questions.first ?? standingQuestion else { return nil }
        question.behind = questions.count > 1 ? questions.count - 1 : nil
        question.text = question.text.clipped(Self.questionLimit)
        question.notes = question.notes?.mapValues { $0.clipped(Self.questionLimit) }
        return question
    }

    mutating func publish(to session: inout Session, at now: Date = .now) {
        let (state, detail) = state
        if command != nil, !session.state.hasPendingWork { resting = (session.state.phase, session.stateSince, session.busySince) }
        session.enter(state, detail: detail, at: now)
        if command == nil {
            if let resting, resting.phase == state.phase { (session.stateSince, session.busySince) = (resting.since, resting.busySince) }
            resting = nil
        }
        if state == .error { session.errorMessage = failure }
        session.turnStartedAt = turnStartedAt
        let owner = session.owner
        (session.turnOpener, session.command, session.handed) = (turnOpener, command, handed)
        if session.owner != owner, session.busySince != nil { session.busySince = now }
        session.question = question
        let roster = subagents.map(\.state)
        if session.subagents != roster { session.subagents = roster }
    }
}

extension Session {
    mutating func enter(_ next: WorkState, detail: String? = nil, at now: Date = .now) {
        if next.phase != state.phase { stateSince = now }
        busySince = next.isWorking || next == .waitingForUser ? busySince ?? now : nil
        if next != .error { errorMessage = nil }
        state = next
        self.detail = detail
    }
}

enum ToolDetail {
    static let limit = 120

    static func line(_ tool: String, _ input: JSONValue?) -> String {
        guard let target = target(input) else { return name(tool).clipped(limit) }
        return (name(tool) + SessionState.detailSeparator + target).clipped(limit)
    }

    /// 给人看的工具名：MCP 工具（`mcp__<服务>__<工具>`，Claude Code 与 Codex 的写法）照 Claude Code 终端写成"服务 - 工具 (MCP)"。
    static func name(_ tool: String) -> String {
        let prefix = "mcp__"
        guard tool.hasPrefix(prefix), let split = tool.dropFirst(prefix.count).range(of: "__") else { return tool }
        let rest = tool.dropFirst(prefix.count)
        return "\(rest[..<split.lowerBound]) - \(rest[split.upperBound...]) (MCP)"
    }

    static func target(_ input: JSONValue?) -> String? {
        let line = ["command", "pattern", "query", "url", "description"].lazy.compactMap { input?[$0]?.string }.first.flatMap(\.firstLine)
        let file = (input?["file_path"]?.string ?? input?["path"]?.string ?? input?["notebook_path"]?.string).map { URL(filePath: $0).lastPathComponent }
        return line ?? file
    }

    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: SessionState.detailSeparator)
    }

}

extension Question {
    /// 各家给一道题配的小标签（几个字）只是把问题说短，有问题时不要它；只给了标签的，标签就是问题。
    static func asked(_ label: String?, _ question: String?) -> String {
        [question, label].compactMap(\.self).first { !$0.isEmpty } ?? ""
    }
}

enum PermissionWording {
    static let denied = "用户在 CuePad 里拒绝了"
    /// 批准问题的按钮：“允许”只这一次；“总是允许”是对方记住这个选择，同样的请求以后不再问
    static let allowOnce = String(localized: "允许"), allowAlways = String(localized: "总是允许"), reject = String(localized: "拒绝")

    /// 对方给的允许有哪几种
    enum Allows {
        /// 只这一次：问“是/否”
        case once
        /// 这一次与总是都给：列“允许、总是允许、拒绝”
        case both
        /// 只给总是（`said` 是对方自己对这一项的说法）：列“拒绝、总是允许”，问题里写明允许就是以后都允许。点下去的是什么，按钮上就写什么；
        /// 拒绝在前，同是否题（数字键 1 是拒绝）：不假思索按下的 1 不该让同类请求以后都不再问
        case alwaysOnly(said: String?)
    }

    enum Decision { case once, always, reject }

    /// 各家 Agent 的批准问题都从这里出
    static func question(_ agent: AgentKind, _ action: String, _ details: [String?], promptID: String?, allows: Allows = .once) -> Question {
        var lines = [String(localized: "允许 \(agent.name) \(action)？")]
        if case .alwaysOnly(let said) = allows {
            lines.append(String(localized: "\(agent.name) 没给“只允许这一次”：选“总是允许”，它以后不再问"))
            if let said, !said.isEmpty { lines.append(String(localized: "\(agent.name) 对这一项的说法：“\(said)”")) }
        }
        let text = (lines + details.compactMap { $0 }).reduce(into: [String]()) { lines, line in
            if !line.isEmpty, !lines.contains(line) { lines.append(line) }
        }.joined(separator: "\n")
        switch allows {
        case .once: return Question(promptID: promptID, kind: .confirm, text: text)
        case .both: return Question(promptID: promptID, kind: .select, text: text, options: [allowOnce, allowAlways, reject])
        case .alwaysOnly: return Question(promptID: promptID, kind: .select, text: text, options: [reject, allowAlways])
        }
    }

    /// 用户答的是哪一种；不是批准问题的答案时 nil
    static func decision(_ answer: AnswerValue) -> Decision? {
        switch answer {
        case .confirmed(true), .option(allowOnce): .once
        case .option(allowAlways): .always
        case .confirmed(false), .option(reject): .reject
        default: nil
        }
    }
}
#endif
