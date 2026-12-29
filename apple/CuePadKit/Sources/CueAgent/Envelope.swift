import CueStore
import CueText
import Foundation

public enum CueEnvelope {
  public struct Input: Sendable {
    public var now: Date
    public var projects: [Project]
    public var changes: [CueChange]
    public var recaps: [Subject: String]
    public var board: CueBoard
    public var duty: CueDuty
    public var wake: CueWake
    public var fired: [Fired]
    public var schedules: [CueMemoryLine]
    /// 这一轮要写的语言（他这句话的语言，他没开口时是界面语言，App 定）。只在系统提示里说一次压不住：该写外语时跟着中文提示写回中文，
    /// 该写中文时也偶尔整段冒英文（Opus 5.6 实测约百句两次），所以每一轮在块尾再说一次。
    public var language: String
    public var quotas: [AccountQuota]
    public var retrying: String?
    public var related: [String]
  }

  public static func read(
    from store: CueStore, wake: CueWake, changes: [CueChange], now: Date, host: String, language: String, retrying: String?, related: [String]
  ) async throws -> Input {
    Input(
      now: now, projects: try await store.projects(), changes: changes, recaps: try await CueTools(store: store).recaps(for: changes),
      board: try await store.cueBoard(), duty: try await store.cueAssignment(),
      wake: wake, fired: try await fired(of: wake, in: store), schedules: try await store.cueScheduleLines(), language: language,
      quotas: try await store.accountQuotas(on: host), retrying: retrying, related: related)
  }

  private static func fired(of wake: CueWake, in store: CueStore) async throws -> [Fired] {
    guard case .schedule(let fires) = wake else { return [] }
    let lines = try await store.cueLines(fires.map(\.line))
    var fired: [Fired] = []
    for fire in fires {
      guard let line = lines.first(where: { $0.id == fire.line }) else { continue }
      let card = if let id = line.task { try await store.card(id) } else { Card?.none }
      fired.append(Fired(line: line, due: fire.due, task: try await card.asyncMap { ($0, try await store.label(of: $0)) }))
    }
    return fired
  }

  public static func render(_ input: Input) -> String {
    var lines = ["<cue>", input.now.formatted(stamp) + "（\(zone(input.now))）"]

    lines.append("项目：" + input.projects.map(\.name).joined(separator: "、"))

    lines.append("变化（上次醒来之后\(input.recaps.isEmpty ? "" : "；缩进的是那件事的近况，同 task peek 的结果")）：" + (input.changes.isEmpty ? "无" : ""))
    var shown = Set<Subject>()
    for change in input.changes {
      let subject = Subject(change), recap = subject.flatMap { input.recaps[$0] }
      lines.append("- " + self.change(change, reply: recap == nil))
      guard let subject, let recap, shown.insert(subject).inserted else { continue }
      lines += recap.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }
    }

    let active = input.board.active
    lines.append("在做 \(active.count) 件" + (active.isEmpty ? "" : "："))
    lines += active.map { "- \(boardLine($0, now: input.now, duty: input.duty, schedules: input.schedules))" }
    let unstarted = input.board.unstarted
    if !unstarted.isEmpty { lines.append("没开工的（他的清单）：" + CueTools.named(unstarted)) }

    lines += related(input.related)

    lines.append("醒来：" + wake(input.wake))
    if case .schedule = input.wake { lines += input.fired.map { "- " + fired($0, now: input.now) } }
    if let retrying = input.retrying { lines.append("上一轮出错重试：\(clip(retrying, 160))；先 peek 核对上一轮做到哪，做过的不重做") }
    let tight = input.quotas.compactMap { CueQuotaWords.tightLine($0, at: input.now) }
    if !tight.isEmpty { lines += ["额度吃紧："] + tight.map { "- " + $0 } }
    lines.append("这一轮你写下的字都用\(input.language)（回复、tell、任务、对会话说的话）")
    lines.append("</cue>")
    return lines.joined(separator: "\n")
  }

  /// 通话里说的、回复要念出来的那几句后面跟的话。先应一声：边写边念，这一声就是他等的时候听到的第一句。
  static let spokenNote = """
    （这是他在通话里说的，听写会有错字，按意思理解。你写的字会边写边念给他听：要动手就先写一个短句应一声再调工具，如「我看一下。」；\
    做完用一两个口语短句说结论。不列条目，不写链接、代码和括号里的编号。）
    """

  public static func delivered(_ pending: [CueMessage], spoken: Set<UUID> = [], files: AttachmentFiles, imagesAsFiles: Bool) -> String {
    pending.map { message in
      let paths = CueFormat.parse(message.text).compactMap { token in
        AttachmentFiles.agentFile(token, imagesAsFiles: imagesAsFiles).flatMap { files.agentLine(key: $0.key, name: $0.name) }
      }
      return ([message.text] + paths).joined(separator: "\n")
    }.joined(separator: "\n\n") + (pending.contains { spoken.contains($0.id) } ? "\n" + spokenNote : "")
  }

  public static func asked(_ pending: [CueMessage]) -> [String] { pending.map(\.text) }

  public static func related(_ found: [String]) -> [String] {
    found.isEmpty ? [] : ["他问的话在会话回复里查到的（按他的词查的，不全；要全用 memory recall）："] + found.map { "- " + $0 }
  }

  public struct Fired: Sendable {
    public var line: CueMemoryLine
    public var due: Date
    public var task: (card: Card, label: String)?

    public init(line: CueMemoryLine, due: Date, task: (card: Card, label: String)?) {
      self.line = line
      self.due = due
      self.task = task
    }
  }

  private static func fired(_ fired: Fired, now: Date) -> String {
    let line = fired.line
    var parts = ["\(line.text)（\(line.repeats.map(CueScheduleWords.repeats) ?? "一次")）"]
    if let task = fired.task { parts.append("任务「\(task.label)」（\(task.card.id.shortID)）") }
    if CueFire.late(fired.due, at: now) { parts.append("本该 \(CueScheduleWords.time(fired.due, now: now))，错过了，现在补上") }
    return parts.joined(separator: " · ")
  }

  private static func wake(_ wake: CueWake) -> String {
    switch wake {
    case .enabled: "刚启用"
    case .message: "他发来新消息"
    case .sessionActivity: "会话有动静"
    case .idle: "空闲，例行看一眼"
    case .schedule: "定时到点"
    }
  }

  public enum Subject: Hashable, Sendable {
    case task(UUID)
    case session(String)

    public init?(_ change: CueChange) {
      if let task = change.task {
        self = .task(task.id)
      } else if let session = change.session {
        self = .session(session.sessionID)
      } else {
        return nil
      }
    }
  }

  private static func change(_ change: CueChange, reply: Bool) -> String {
    let label: String =
      switch change.kind {
      case .settled: change.interrupted ? state(.known(.interrupted)) : change.arrival == nil ? "歇下" : "它等的停下了"
      case .waitingForUser: "等回答"
      case .failed: "出错"
      case .undelivered: "发送失败"
      case .done: "完成"
      case .stalled: "等子代理 \(Int(SessionState.stallAfter / 60)) 分钟没动静"
      case .asked: change.stop == nil ? "问过你，这一停归他" : "问你，在等你回话"
      case .told: "告诉你"
      }
    let his = [.settled, .waitingForUser].contains(change.kind) && !change.interrupted && change.session?.turnOpener?.cue == false
    var text = "[\(label)\(his ? " · 他开的一轮" : "")] \(where_(change))" + (change.tier.map { "（\(tierNote($0))）" } ?? "")
    if change.kind == .waitingForUser, let question = change.session?.answerableQuestion {
      text += "：\(asked(question, 120))"
    } else if case .stopped(let awaited)? = change.arrival {
      text += "：\(sessionName(awaited))\(state(awaited.state))" + (awaited.lastReply.map { " · 回复：\(clip($0, 160))" } ?? "")
    } else if change.arrival == .gone {
      text += "：那条会话已经不在了"
    } else if let detail = change.detail, !detail.isEmpty {
      text += "：\(clip(detail, 120))"
    }
    if !change.heard.isEmpty {
      text += ([.asked, .told].contains(change.kind) ? "：" : "；停下前问你：") + change.heard.map { clip($0.text, Int.max) }.joined(separator: "；")
    }
    if reply, let reply = change.recap?.lastReply, !reply.isEmpty { text += " · 回复：\(clip(reply, 160))" }
    return text
  }

  static func boardLine(_ item: CueBoardItem, now: Date, duty: CueDuty, schedules: [CueMemoryLine]) -> String {
    let name = item.name
    var parts = ["\(name.title)（\(item.task.id.shortID)）"]
    if let line = schedules.first(where: { $0.task == item.task.id }) {
      if let repeats = line.repeats {
        parts.append("定时 \(CueScheduleWords.repeats(repeats))（做完这一次不 done）")
      } else if let at = line.remindAt {
        parts.append("定时 \(CueScheduleWords.time(at, now: now))")
      }
    }
    if let progress = item.progress { parts.append("子任务 \(progress.done)/\(progress.total)") }
    guard item.leaves.count > 1 else {
      let leaf = item.leaves[0]
      return (parts + leafParts(leaf, of: item.task.id, named: name.step, now: now, duty: duty)).joined(separator: " · ")
    }
    parts.append("同时在做 \(item.leaves.count) 步：")
    return ([parts.joined(separator: " · ")] + item.leaves.map { leaf in
      "  - " + leafParts(leaf, of: item.task.id, named: "\(TaskName(task: item.task, step: leaf.leaf, session: leaf.session?.title).label)（\(leaf.leaf.id.shortID)）", now: now, duty: duty).joined(separator: " · ")
    }).joined(separator: "\n")
  }

  /// 这一行前面已写着它归属的那件事的名字（`TaskName`），会话不再报自己的标题。
  static func sessionLine(_ session: SessionState, now: Date, duty: CueDuty) -> String {
    var parts = ["会话（\(session.shortID)）", tierNote(duty.tier(of: session)), "\(state(session.state)) \(duration(now.timeIntervalSince(session.stateSince)))"]
    if let note = leftNote(session, now: now, duty: duty) { parts.append(note) }
    if let recent = recent(session) { parts.append("近况：\(clip(recent, 80))") }
    return parts.joined(separator: " · ")
  }

  /// 停在他手里、还没轮到 Cue 的写明白，它才不去推；在等 Cue 回话的、等别的会话的每次都写，它才不会忘。
  static func leftNote(_ session: SessionState, of task: UUID? = nil, now: Date, duty: CueDuty) -> String? {
    if duty.stoppedByYou(session) { return "他叫停的，等他回" }
    if duty.wait(of: session) == .cue { return "问了你，在等你回话" }
    var notes: [String] = []
    if session.waitsForYou(duty), !duty.owes(session, at: now) { notes.append(session.state == .known(.waitingForUser) ? "在问他" : "新回复") }
    if let until = task.flatMap({ duty.laters[$0] }), session.waitsSince <= until { notes.append("他看过，先放着，不用提醒") }
    if let wait = duty.waiting(session) { notes.append("你让它等会话（\(wait.on.prefix(8))）") }
    return notes.isEmpty ? nil : notes.joined(separator: " · ")
  }

  static func tierNote(_ tier: CueTier) -> String {
    switch tier {
    case .yours: "他自己来"
    case .push: "推进"
    case .full: "全权"
    }
  }

  static func sessionName(_ session: SessionState) -> String { "会话「\(session.title)」（\(session.shortID)）" }

  private static func leafParts(_ leaf: CueBoardLeaf, of task: UUID, named name: String?, now: Date, duty: CueDuty) -> [String] {
    let state = leaf.session.map { state($0.state) } ?? (leaf.launching ? "正在开会话" : leaf.sending ? "发送中" : "没开工")
    var parts = ["\(name.map { "\($0) › " } ?? "")\(state) \(duration(now.timeIntervalSince(leaf.since)))"]
    if let session = leaf.session { parts.append(tierNote(duty.tier(of: session))) }
    if let session = leaf.session, let note = leftNote(session, of: task, now: now, duty: duty) { parts.append(note) }
    if let session = leaf.session, let recent = recent(session) { parts.append("近况：\(clip(recent, 80))") }
    return parts
  }

  private static func recent(_ session: SessionState) -> String? {
    if session.state == .known(.waitingForUser), let question = session.question { return asked(question, 80) }
    guard session.state.isWorking else { return nil }
    return session.detail ?? session.pendingPrompt.map { "在处理：\($0)" }
  }

  static func state(_ state: Open<WorkState>) -> String {
    switch state.known {
    case .thinking, .tool, .compacting: "工作中"
    case .delegating: "等子代理交回"
    case .reviewing: "交付的在被审查"
    case .waitingForUser: "等回答"
    case .settled: "空闲"
    case .error: "出错"
    case .ended: "已结束"
    case .interrupted: "做到一半被打断"
    case nil: state.rawValue
    }
  }

  private static func where_(_ change: CueChange) -> String {
    guard let task = change.task else { return change.session.map(sessionName) ?? "" }
    let name = TaskName(task: task, step: change.leaf, session: change.session?.title)
    let base = "\(name.title)（\(task.id.shortID)）" + (task.status == .done ? "（已完成）" : "")
    return name.step.map { "\(base) › \($0)" } ?? base
  }

  /// 一问在 Cue 眼里的样子：能答的带上标识（`Question.tag`），say 作答时照抄回来，答的就是它看过的这一问。
  static func asked(_ question: Question, _ limit: Int) -> String {
    (question.isAnswerable ? question.tag.map { "[问题 \($0)] " } ?? "" : "") + clip(question.text, limit)
  }

  static func options(_ question: Question) -> String {
    let options = question.options.map { option in question.notes?[option].map { "\(option)：\(clip($0, 120))" } ?? option }
    return options.isEmpty ? "" : "（\(question.multiple == true ? "能选几项：" : "")\(options.joined(separator: " / "))）"
  }

  static func clip(_ text: String, _ limit: Int) -> String {
    let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    return flat.clipped(limit)
  }

  static func duration(_ seconds: TimeInterval) -> String {
    let minutes = max(0, Int(seconds / 60))
    if minutes < 1 { return "不到 1 分钟" }
    if minutes < 60 { return "\(minutes) 分钟" }
    if minutes < 48 * 60 { return "\(minutes / 60) 小时" + (minutes % 60 == 0 ? "" : " \(minutes % 60) 分") }
    return "\(minutes / 1440) 天"
  }

  static func zone(_ date: Date) -> String {
    let offset = TimeZone.current.secondsFromGMT(for: date), minutes = abs(offset) / 60
    return "UTC\(offset < 0 ? "-" : "+")\(minutes / 60)" + (minutes % 60 == 0 ? "" : ":" + String(format: "%02d", minutes % 60))
  }

  private static var stamp: Date.VerbatimFormatStyle {
    .init(
      format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) 周\(weekday: .narrow) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
      locale: Locale(identifier: "zh_CN"), timeZone: .current, calendar: Calendar(identifier: .gregorian))
  }
  static var clock: Date.VerbatimFormatStyle {
    .init(
      format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
      timeZone: .current, calendar: Calendar(identifier: .gregorian))
  }

  static var monthDay: Date.VerbatimFormatStyle {
    .init(format: "\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))
  }

  static var fullDay: Date.VerbatimFormatStyle {
    .init(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian))
  }
}
