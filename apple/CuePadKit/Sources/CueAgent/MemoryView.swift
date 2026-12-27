import CueStore
import Foundation

/// 开新对话时交给 Cue 的记忆：重点之外的（重点在系统提示里，`CuePrompt.rules`）只带最近的原文，更早的它自己查（`memory recall`）。
public enum CueMemoryView {
  /// 正文合起来最多带这么多字节
  private static let budget = 24 * 1024

  public static func render(_ lines: [CueMemoryLine]) -> String? {
    guard !lines.isEmpty else { return nil }
    var room = budget
    let recent = lines.reversed().prefix { line in
      room -= line.text.utf8.count
      return room >= 0
    }.reversed()
    let older = lines.count - recent.count, rest = older > 0 ? "这里只有最近的，更早的还有 \(older) 条没列出，用 memory recall 查" : "全部在这里"
    return (["<memory>", "你的记忆（重点在系统提示里；其余从早到晚，\(rest)。一条是 UUID 记下的日期 [他] 正文，[他] 是他的原话）："] + recent.map { $0.shown() } + ["</memory>"])
      .joined(separator: "\n")
  }
}

extension CueMemoryLine {
  func shown(now: Date = .now) -> String {
    "\(id.uuidString.lowercased()) \(Self.day(createdAt, now: now)) " + (source == .known(.you) ? "[他] " : "") + schedule(now: now) + text
  }

  private func schedule(now: Date) -> String {
    if let repeats { return "定时 \(CueScheduleWords.repeats(repeats))：" }
    guard let remindAt else { return "" }
    return "定时 \(Self.day(remindAt, now: now)) \(remindAt.formatted(CueEnvelope.clock))："
  }

  private static func day(_ date: Date, now: Date) -> String {
    let calendar = Calendar(identifier: .gregorian)
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    return date.formatted(sameYear ? CueEnvelope.monthDay : CueEnvelope.fullDay)
  }
}
