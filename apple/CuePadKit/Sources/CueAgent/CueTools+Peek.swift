import CueStore
import CueText
import Foundation

extension CueTools {
  func board() async throws -> Result {
    let board = try await store.cueBoard()
    let duty = try await store.cueAssignment()
    let schedules = try await store.cueScheduleLines()
    let recent = try await store.cueRecentlyDone(limit: Self.recentlyDone)
    let items = board.tasks
    let names = Dictionary(uniqueKeysWithValues: try await store.projects().map { ($0.id, $0.name) })
    let now = Date()
    var lines: [(text: String, isItem: Bool)] = [], group: UUID?
    for item in items {
      if item.task.projectID != group {
        group = item.task.projectID
        lines.append(((names[item.task.projectID] ?? "") + "：", false))
      }
      lines.append(("- " + CueEnvelope.boardLine(item, now: now, duty: duty, schedules: schedules), true))
    }
    let total = items.count
    let room = Self.overviewLimit - 1 - (recent.isEmpty ? 0 : recent.count + 1)
    if lines.count > room {
      lines = Array(lines.prefix(room - 1))
      if lines.last?.isItem == false { lines.removeLast() }
      lines.append(("还有 \(total - lines.filter(\.isItem).count) 件", false))
    }
    if !recent.isEmpty {
      lines.append(("最近完成的（他接着交代其中一件的下一步：edit 加子任务再 start；在它的会话上做另一件事：add 带 session）：", false))
      lines += recent.map {
        let name = TaskName(task: $0.task, session: $0.session.title).title
        return ("- \(name)（\($0.task.id.shortID)） · " + CueEnvelope.sessionLine($0.session, now: now, duty: CueDuty(name: duty.name, tiers: duty.tiers)), true)
      }
    }
    return .ok(
      (total == 0 ? "没有没做完的事。" : "没做完的 \(total) 件，在做 \(board.active.count) 件：")
        + (lines.isEmpty ? "" : "\n" + lines.map(\.text).joined(separator: "\n")))
  }

  public func recaps(for changes: [CueChange]) async throws -> [CueEnvelope.Subject: String] {
    var recaps: [CueEnvelope.Subject: String] = [:], seen = Set<CueEnvelope.Subject>(), room = Self.recapBudget
    for change in changes where change.kind != .done {
      guard let subject = CueEnvelope.Subject(change), seen.insert(subject).inserted, let text = try await recap(change), text.count <= room else { continue }
      recaps[subject] = text
      room -= text.count
    }
    return recaps
  }

  private func recap(_ change: CueChange) async throws -> String? {
    if let task = change.task { return try await peek(task).text }
    return try await change.session.asyncMap { try await peek($0).text }
  }

  static let recapBudget = 12_000

  static let recentlyDone = 5

  public static let latestReplyLimit = 4000
  static let latestReplyHead = 1000
  static let latestSaidLimit = 300

  static let overviewLimit = 60
  static let filesListed = 20

  public static func agentName(_ session: SessionState) -> String { session.agent.known?.name ?? "Agent" }

  /// 超过 `latestReplyLimit` 的长文（回答、任务正文）留开头与结尾、截掉中间，截掉处换成 `note(截掉的字数)` 一行。
  public static func clippedLong(_ text: String, note: (Int) -> String) -> String {
    let cut = text.count - latestReplyLimit
    guard cut > 0 else { return text }
    return "\(text.prefix(latestReplyHead))\n\(note(cut))\n\(text.suffix(latestReplyLimit - latestReplyHead))"
  }

  func peek(_ card: Card) async throws -> Result {
    let detail = try await store.cueTaskDetail(card.id)
    let now = store.timing.now(), duty = try await store.cueAssignment()
    let project = try await store.projects().first { $0.id == detail.task.projectID }?.name
    var lines = [
      "\(try await quoted(detail.task))（\(detail.task.id.shortID)）" + (project.map { " · 项目「\($0)」" } ?? "")
        + (detail.progress.map { " · 子任务 \($0.done)/\($0.total)" } ?? "") + " · " + status(detail.task)
    ]
    let lastUse = Dictionary(detail.leaves.enumerated().compactMap { index, leaf in leaf.session.map { ($0.session.sessionID, index) } }) { _, later in later }
    for (index, leaf) in detail.leaves.enumerated() {
      var head = leaf.leaf.id == detail.task.id ? "-" : "- \(try await quoted(leaf.leaf))（\(leaf.leaf.id.shortID)）\(status(leaf.leaf))"
      if let session = leaf.session, lastUse[session.session.sessionID] != index {
        lines.append(head + " · 会话同后面的一步")
        if let rest = leaf.leaf.rest { lines.append("  正文：\(Self.body(rest))") }
        continue
      }
      if let session = leaf.session {
        head += " · " + Self.sessionHead(session.session, of: detail.task.id, now: now, duty: duty)
      } else if let request = leaf.handoffs.last, case .preparing(let reason) = Speech.trip(request, at: .always(at: now)) {
        head += " · \(reason)（原请求仍保留，不要重复开工）"
      } else {
        head += leaf.handoffs.isEmpty ? " · 没有会话" : " · 前次投送尚未确认（可能已经执行，先核对，不要重复开工）"
      }
      lines.append(head)
      if let session = leaf.session { lines += Self.subagentLines(session.session, now: now) }
      let opened = leaf.session.map { Self.opening(in: $0, body: leaf.leaf.body) } ?? false
      if !opened, let rest = leaf.leaf.rest {
        lines.append("  正文：\(Self.body(rest))")
        if CueFormat.plainText(rest).count <= Self.latestReplyLimit { try await store.noteRead(leaf.leaf, by: CueStore.cueReader) }
      }
      if let session = leaf.session { lines += Self.conversation(session, opening: opened ? leaf.leaf.body : nil) }
    }
    lines += deliveredLines(try await store.deliverables(of: detail.task.id))
    return .ok(lines.joined(separator: "\n"))
  }

  func peek(_ session: SessionState) async throws -> Result {
    guard let detail = try await store.cueSessionDetail(session.sessionID) else { throw Failure("找不到会话「\(session.title)」") }
    let bound = try await store.sessionOwners([session.sessionID])[session.sessionID]?.leaf
    let duty = try await store.cueAssignment()
    var lines = ["会话「\(session.title)」（\(session.shortID)）· " + Self.sessionHead(detail.session, now: Date(), duty: duty)]
    if let bound { lines.append("绑着：\(try await quoted(bound))（\(bound.id.shortID)）\(status(bound))") }
    lines += Self.subagentLines(detail.session, now: Date())
    lines += Self.conversation(detail)
    lines += deliveredLines(try await store.previews(of: session.sessionID))
    return .ok(lines.joined(separator: "\n"))
  }

  /// 会话在回答里摆给他看的，最近的每份一行：id（提问与做完的 show 照它点名）、名字、类型、摆出来的时刻与本机路径（读文件工具按扩展名认类型，本机那份的扩展名由附件的键定）。
  private func deliveredLines(_ previews: [PreviewItem]) -> [String] {
    let previews = previews.filter { !$0.isMissing }
    guard !previews.isEmpty else { return [] }
    let recent = previews.suffix(Self.filesListed)
    let count = recent.count < previews.count ? " \(previews.count) 份，这里是最近 \(recent.count) 份" : ""
    return ["作品\(count)（id，图片、PDF 用 read 打开）："] + recent.map { preview in
      "  - \(preview.id.shortID) 「\(preview.title)」\(preview.kind?.label ?? preview.name) · \(Self.clock(preview.createdAt)) · "
        + (store.files.fileURL(for: preview.key)?.path ?? "还没同步到这台 Mac")
    }
  }

  private static func clock(_ date: Date) -> String {
    date.formatted(.verbatim("\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)", timeZone: .current, calendar: .current))
  }

  static func sessionHead(_ session: SessionState, of task: UUID? = nil, now: Date, duty: CueDuty) -> String {
    var head = "\(agentName(session))会话「\(session.title)」\(CueEnvelope.state(session.state)) \(CueEnvelope.duration(now.timeIntervalSince(session.stateSince)))"
    if let note = CueEnvelope.leftNote(session, of: task, now: now, duty: duty) { head += " · " + note }
    if let question = session.question {
      head += " · 提问：\(CueEnvelope.asked(question, 120))" + CueEnvelope.options(question)
    }
    return head
  }

  private static func subagentLines(_ session: SessionState, now: Date) -> [String] {
    guard !session.subagents.isEmpty else { return [] }
    let running = session.subagents.count(where: \.isRunning)
    return ["  子代理 \(session.subagents.count) 个，" + (running == 0 ? "都不在跑：" : "\(running) 个在跑：")]
      + session.subagents.map { agent in
        "  - \(agent.name)：\(subagentPhase(agent, now: now))" + (agent.action.isEmpty ? "" : "「\(CueEnvelope.clip(agent.action, 120))」")
      }
  }

  private static func subagentPhase(_ agent: SubagentState, now: Date) -> String {
    let settled = agent.settledAt.map { " \(clock($0))" } ?? ""
    return switch agent.phase.known {
    case .running: "在跑" + (agent.progressAt.map { now.timeIntervalSince($0) >= 60 ? "，\(CueEnvelope.duration(now.timeIntervalSince($0)))没动静" : "" } ?? "")
    case .review: "在被审查"
    case .paused: "临时故障，等到点自动续跑"
    case .done: "交回了" + settled
    case .failed: "失败了" + settled
    case .rejected: "审查没通过" + settled
    case .interrupted: "被停下" + settled
    case .idle: "空闲"
    case nil: agent.phase.rawValue
    }
  }

  private static func conversation(_ detail: CueSessionDetail, opening: String? = nil) -> [String] {
    var lines: [String] = [], listed = Set(detail.recent.filter { $0.saidByCue(detail.origins) }.map { flat(CueFormat.plainText($0.text)) })
    let earlier = detail.earlier.map { CueFormat.plainText($0.text) }.filter { listed.insert(flat($0)).inserted }
    if !earlier.isEmpty {
      lines.append("  你更早对它说过的（交回时逐件核对做到没有，没做到的不算做完）：")
      lines += earlier.map { said in "  - " + (opening.map { same(said, $0) } == true ? "（开工的第一句，即标题与正文）" : "") + flat(said) }
    }
    let latest = detail.recent.lastIndex { $0.role == .known(.pi) }
    let agent = agentName(detail.session)
    for (index, message) in detail.recent.enumerated() {
      let text = CueFormat.plainText(message.text)
      guard index == latest else {
        let byCue = message.role != .known(.pi) && message.saidByCue(detail.origins)
        let caller = message.origin(detail.origins)?.caller
        let who = message.role == .known(.pi) ? agent : byCue ? "你" : caller.map { "叫它来的会话 \($0.prefix(8))" } ?? "他"
        let opens = byCue && opening.map { same(text, $0) } == true
        lines.append("  \(who)\(opens ? "（开工的第一句，即标题与正文）" : "")：\(byCue ? flat(text) : CueEnvelope.clip(text, 300))")
        continue
      }
      let full = clippedLong(text) { "（中间截掉 \($0) 字；要找其中的话用 memory recall 查那里的词）" }
      lines.append("  \(agent)（最新的回答）：\n" + indented(full))
    }
    if let said = detail.session.pendingTools?.lastSaid?.target {
      lines.append("  \(agent)（这一轮还没答完，到目前最后说的）：\n" + indented(CueEnvelope.clip(CueFormat.plainText(said), latestSaidLimit)))
    }
    return lines
  }

  private static func indented(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 }.joined(separator: "\n")
  }

  /// 正文是之后对照着验收的清单：整段给出，超过 `latestReplyLimit` 才截掉中间并写明截了多少。
  private static func body(_ rest: String) -> String {
    clippedLong(CueFormat.plainText(rest)) { "（正文中间截掉 \($0) 字）" }
  }

  private static func opening(in detail: CueSessionDetail, body: String) -> Bool {
    (detail.earlier + detail.recent).contains { $0.role != .known(.pi) && $0.saidByCue(detail.origins) && same(CueFormat.plainText($0.text), body) }
  }

  private static func same(_ said: String, _ body: String) -> Bool { flat(said) == flat(CueFormat.plainText(body)) }

  private static func flat(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

  private func status(_ card: Card) -> String {
    switch card.status {
    case .done: "完成"
    case .inProgress: "进行中"
    case .todo: "待办"
    case nil: ""
    }
  }
}
