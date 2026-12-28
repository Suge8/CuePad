import CueStore
import CueText
import Foundation

extension CueTools {
  static func excerpt(_ text: String, around words: [String]) -> String {
    let flat = CueEnvelope.clip(text, Int.max)
    var hits: [(word: Int, at: Int, end: Int)] = []
    for (index, word) in words.enumerated() where !word.isEmpty {
      var from = flat.startIndex
      while let range = flat.range(of: word, options: .caseInsensitive, range: from..<flat.endIndex) {
        hits.append((index, flat.distance(from: flat.startIndex, to: range.lowerBound), flat.distance(from: flat.startIndex, to: range.upperBound)))
        from = range.upperBound
      }
    }
    func rank(_ start: Int) -> (Int, Int, Int) {
      let inside = hits.filter { $0.at >= start && $0.end < start + excerptLimit }
      return (Set(inside.map(\.word)).count, inside.count, -start)
    }
    guard let start = hits.map({ max(0, $0.at - excerptLead) }).max(by: { rank($0) < rank($1) }) else { return flat.clipped(excerptLimit) }
    return (start == 0 ? "" : "…") + String(flat.dropFirst(start)).clipped(excerptLimit)
  }

  static let excerptLimit = 200
  static let excerptLead = 40

  func replyLine(_ reply: CueRecall.Reply, around words: [String]) -> String {
    let name = reply.session.map(CueEnvelope.sessionName) ?? "会话（\(reply.message.sessionID.prefix(8))）", said = reply.message.role == .known(.user) ? "他说" : "回复"
    return "\(name) \(iso(reply.message.at)) \(said)：\(Self.excerpt(reply.message.text, around: words))"
  }

  func memory(_ args: Args) async throws -> Result {
    switch try args.required("action") {
    case "save":
      let heard = try await saidNow(), text = try args.required("text")
      guard let olds = args.raw["replaces"] == nil ? [] : args.raw["replaces"] as? [[String: Any]] else { throw Failure("replaces 每条写成 {id,text}，没记") }
      // 同一句再记，换掉旧的那条
      var replaced = try await store.cueMemory().filter { Self.bare($0.text) == Self.bare(text) }
      for old in olds {
        let line = try await references.line(Args(old))
        guard line.remindAt == nil else { throw Failure("「\(line.text)」是定时，不是记忆，没记：不再定时就 forget 它") }
        if !replaced.contains(where: { $0.id == line.id }) { replaced.append(line) }
      }
      let said = try await quote(try args.required("said"), in: heard, replacing: replaced)
      let line = try await store.noteCueLine(text, said: said, source: .you, pinned: true, replacing: replaced.map(\.id))
      return .ok("记住了（\(line.id.shortID)）" + (replaced.isEmpty ? "" : "，换掉了" + replaced.map { "「\($0.text)」" }.joined()) + "。")
    case "forget":
      let line = try await references.line(args)
      if line.remindAt == nil { _ = try await saidNow() }
      try await store.forgetCueLine(line.id)
      return .ok("忘掉了「\(line.text)」。")
    case "recall":
      let query = try args.required("query")
      let found = try await store.recallCue(query)
      let words = CueStore.recallWords(query)
      var lines = found.messages.map { "对话 \(iso($0.createdAt)) \($0.author.rawValue)：\(Self.excerpt(CueFormat.plainText($0.text), around: words))" }
      for card in found.cards { lines.append("\(card.isTask ? "任务" : "灵感")\(try await quoted(card))（\(card.id.shortID)）") }
      lines += found.replies.map { replyLine($0, around: words) }
      let more = found.unlisted
      let unlisted = [("对话", more.messages), ("任务", more.cards), ("会话回复", more.replies)].filter { $0.1 > 0 }
      if !unlisted.isEmpty {
        lines.append("还有命中没列出：" + unlisted.map { "\($0.0) \($0.1) 条" }.joined(separator: "、") + "。要查全就加上更具体的词、换个说法再查。")
      }
      return .ok(lines.isEmpty ? "没找到。" : lines.joined(separator: "\n"))
    case "remind":
      let raw = try args.required("at")
      guard let at = Self.date(raw) else { throw Failure("at 写 ISO 8601（2026-10-15T09:00:00+08:00）或 yyyy-MM-dd HH:mm（本机时区）") }
      guard at > Date() else { throw Failure("定时的第一次已经过了：\(raw)") }
      let repeats = try args.string("repeat").map { rule in
        guard let repeats = CueRepeat(rule: rule, time: at) else {
          throw Failure("repeat 写 FREQ=DAILY、FREQ=WEEKLY;BYDAY=MO,TH 或 FREQ=MONTHLY;BYMONTHDAY=1（时刻取 at 的）：\(rule)")
        }
        return repeats
      }
      let task = try await args.string("task").asyncMap { try await self.references.task($0) }
      if let task, task.completedAt != nil || task.archivedAt != nil {
        throw Failure("\(try await quoted(task))已完成或已归档：定时只挂在没完成的任务上")
      }
      let line = try await store.noteCueLine(try args.required("text"), source: .cue, remindAt: at, repeats: repeats, task: task?.id)
      let kind = line.repeats.map(CueScheduleWords.repeats) ?? "一次"
      let on = if let task { "，挂在\(try await quoted(task))上" } else { "" }
      return .ok("定好了（\(line.id.shortID)，\(kind)\(on)），\(iso(at)) 第一次叫醒你；不再定时就 forget 它。")
    case "schedules":
      let lines = try await CueMemoryView.schedules(in: store)
      return .ok(lines.isEmpty ? "没有定时。" : lines.joined(separator: "\n"))
    case let other: throw Failure("memory 没有 \(other)：可用 save / forget / recall / remind / schedules")
    }
  }

  /// 他这一轮说的话。记忆只跟着他的话变：他没在跟 Cue 说话，就不记、不换、不忘；定时不算，Cue 自己能定、能撤。
  private func saidNow() async throws -> [String] {
    let said = try await store.cueSaidInHand()
    guard !said.isEmpty else {
      throw Failure("他这会儿没在跟你说话，记忆没动：只管一件事的写进那件任务，到点的用 remind，以后要做、要他验的 task add 不开工")
    }
    return said
  }

  /// 每条记忆都带着他的原话：要原样在他对 Cue 说过的话里，或就是换掉的那条他亲手写的（空白不计）。Cue 替他概括的那句不算他的话。
  private func quote(_ raw: String, in heard: [String], replacing: [CueMemoryLine]) async throws -> String {
    let said = raw.trimmingCharacters(in: .whitespacesAndNewlines), key = Self.bare(said)
    guard CueMemoryLine.fits(said) else { throw Failure("said 太长（最多 \(CueMemoryLine.maxLength) 字），没记：只摘说这条的那几个字") }
    func quoted(_ texts: [String]) -> Bool { texts.contains { Self.bare($0).contains(key) } }
    if quoted(heard + replacing.filter { $0.said == nil && $0.source == .known(.you) }.map(\.text)) { return said }
    guard quoted(try await store.cueHeard()) else { throw Failure("said 的「\(said)」不在他的原话里，没记：只摘抄他说的，一字不改") }
    return said
  }

  /// 比对抄来的话时不计空白
  static func bare(_ text: String) -> String { text.filter { !$0.isWhitespace } }

  private static func date(_ raw: String) -> Date? {
    if let date = try? Date(raw, strategy: .iso8601) { return date }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss"] {
      formatter.dateFormat = format
      if let date = formatter.date(from: raw) { return date }
    }
    return nil
  }
}
