import CueStore
import CueText
import Foundation

public enum CueView {
  /// 对话合起来最多这么多字；经过另算，只带最近几轮。
  public static let budget = 6000
  public static let fetched = 1000
  static let hisLimit = 2000
  static let yourLimit = 300
  static let roundLimit = 300
  static let roundsKept = 8

  public static func render(_ messages: [CueMessage]) -> String? {
    var kept: [Entry] = [], total = 0, rounds = 0
    for message in messages.reversed() {
      guard let line = line(message, CueEnvelope.clip(CueFormat.plainText(message.text), Int.max)) else { continue }
      if [.known(.note), .known(.round)].contains(message.author) {
        guard rounds < roundsKept else { continue }
        rounds += 1
      } else {
        total += line.count
        guard total <= budget else { break }
      }
      kept.append(Entry(at: message.createdAt, text: line))
    }
    guard !kept.isEmpty else { return nil }
    let calendar = Calendar(identifier: .gregorian)
    var lines = ["<view>", header], day: DateComponents?
    for (index, event) in kept.reversed().enumerated() {
      let today = calendar.dateComponents([.year, .month, .day], from: event.at)
      let date = today == day ? "" : event.at.formatted(CueEnvelope.monthDay) + " "
      day = today
      lines.append("#\(index + 1) \(date)\(event.at.formatted(CueEnvelope.clock)) \(event.text)")
    }
    lines.append("</view>")
    return lines.joined(separator: "\n")
  }

  static let header = "你和他最近的对话、会话对你说的与你此前每一轮的经过（从早到晚，一条一行：#序号 时刻）。这只是最后一小段，更早的对话不在这里、往往比这多得多：他问起自己的事（说过的、做过的、有几次、一共多少、最近一次、他的情况与喜好），或要你推荐、出主意，先用 memory recall 查全再答；这里没有不等于没有。"

  private struct Entry {
    var at: Date
    var text: String
  }

  private static func line(_ message: CueMessage, _ text: String) -> String? {
    switch message.author.known {
    case .you: message.deliveredAt == nil ? nil : speaker(message) + "：" + whole(text)
    case .cue, .session: text.isEmpty ? nil : speaker(message) + "：" + text.clipped(yourLimit)
    case .note, .round: round(message.tools)
    case nil: nil
    }
  }

  static func speaker(_ message: CueMessage) -> String {
    switch message.author.known {
    case .you: "他"
    case .session:
      message.heard.flatMap { heard in
        heard.session.map { "会话「\(message.place(session: $0)?.name ?? "")」（\($0.prefix(8))）\(heard.kind == .asked ? "问你" : "告诉你")" }
      } ?? "会话"
    case .cue, .note, .round, nil: "你"
    }
  }

  /// 他的话整条带上：睡前那句交代、临时改的主意都靠它接着。贴进来的长文才截掉中间。
  private static func whole(_ said: String) -> String {
    let cut = said.count - hisLimit
    return cut > 0 ? "\(said.prefix(hisLimit / 2))…（中间截掉 \(cut) 字）…\(said.suffix(hisLimit / 2))" : said
  }

  private static func round(_ tools: ChatMessage.Tools?) -> String? {
    let steps = (tools?.items ?? []).filter { $0.kind != .said && $0.kind != .ask }.map { $0.target + ($0.failed ? "（没成）" : "") }
    guard !steps.isEmpty else { return nil }
    return ("你这一轮：" + steps.joined(separator: "；")).clipped(roundLimit)
  }
}
