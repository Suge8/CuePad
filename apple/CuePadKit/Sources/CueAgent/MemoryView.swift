import CueStore
import Foundation

/// Cue 记得的全部，开新对话时带上，中途改了再给一份；底下是还没到点的定时。这些话会留在对话里好几天，日期一律写全。
public enum CueMemoryView {
  public static func read(_ memory: [CueMemoryLine], from store: CueStore) async throws -> String {
    let bytes = CueMemoryLine.bytes(memory), full = CueMemoryLine.pinnedHard, timed = try await schedules(in: store)
    let over = bytes > full ? ["记得太多了（\(bytes / 1024)KB，超过 \(full / 1024)KB）：他下次跟你说话时，顺带问一句要不要整理。"] : []
    return (["<memory>"] + over + (memory.isEmpty ? ["还没有。"] : memory.map(line)) + (timed.isEmpty ? [] : ["定时："] + timed) + ["</memory>"])
      .joined(separator: "\n")
  }

  /// 全部定时：做什么、下一次、怎么重复、挂在哪件任务上。
  static func schedules(in store: CueStore) async throws -> [String] {
    var shown: [String] = []
    for line in try await store.cueScheduleLines() {
      var parts = ["- \(line.text)（\(line.id.shortID)）", line.repeats.map(CueScheduleWords.repeats) ?? "一次"]
      if let next = line.remindAt { parts.insert("下一次 \(next.formatted(CueEnvelope.fullDay)) \(next.formatted(CueEnvelope.clock))", at: 1) }
      if let id = line.task, let card = try await store.card(id) { parts.append("挂在「\(try await store.label(of: card))」（\(card.id.shortID)）") }
      shown.append(parts.joined(separator: " · "))
    }
    return shown
  }

  /// 一条记忆连它的出处：哪天、他怎么说的。
  private static func line(_ line: CueMemoryLine) -> String {
    let origin = line.said.map { "他说「\($0)」" } ?? (line.source == .known(.you) ? "他说的" : "你记的")
    return "- \(line.text)（\(line.id.shortID)） · \(line.createdAt.formatted(CueEnvelope.fullDay)) \(origin)"
  }
}
