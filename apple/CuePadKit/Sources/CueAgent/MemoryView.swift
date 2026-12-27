import CueStore
import Foundation

/// Cue 手上的记忆：重点每个班次写进系统提示；其余在开新对话时交给它，只带最近的原文，更早的它自己查（`memory recall`）。
public struct CueMemoryView: Equatable, Sendable {
  public let pinned: [CueMemoryLine]
  private let recent: [CueMemoryLine]
  /// 放不下、没带上的有几条
  private let older: Int

  /// 其余的正文合起来最多带这么多字节
  private static let limit = 24 * 1024

  public init(_ lines: [CueMemoryLine]) {
    let others = lines.filter { !$0.pinned }
    var room = Self.limit
    let fits = others.reversed().prefix { line in
      room -= line.text.utf8.count
      return room >= 0
    }
    pinned = lines.filter(\.pinned)
    recent = fits.reversed()
    older = others.count - fits.count
  }

  public var pinnedText: String {
    guard !pinned.isEmpty else { return "还没有。" }
    let bytes = CueMemoryLine.bytes(pinned)
    var out = ["\(pinned.count) 条，\(Self.kilobytes(bytes)) / \(Self.kilobytes(CueMemoryLine.pinnedHard))"]
    if bytes > CueMemoryLine.pinnedHard {
      out[0] += "：超了。按整理记忆的原则用 note replaces 合并重复项，过时的 forget，不必是重点的 pin false"
    }
    out += pinned.map { $0.shown() }
    return out.joined(separator: "\n")
  }

  private static func kilobytes(_ bytes: Int) -> String {
    (Double(bytes) / 1024).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX"))) + "KB"
  }

  public var viewText: String? {
    guard !recent.isEmpty else { return nil }
    let rest = older > 0 ? "这里只有最近的，更早的还有 \(older) 条没列出，用 memory recall 查" : "全部在这里"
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
