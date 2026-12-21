import Foundation

public struct ToolCallDetail: Codable, Equatable, Sendable {
  public var command: String?
  public var diff: String?
  public var output: String
  public var clipped: Bool
  /// 写进记录的那一刻（`ChatMessage.Tools.open`）；超了详情预算先丢最早的
  public var openedAt: Date? = nil

  public init(command: String? = nil, diff: String? = nil, output: String = "", clipped: Bool = false) {
    self.command = command
    self.diff = diff
    self.output = output
    self.clipped = clipped
  }

  public var isEmpty: Bool { command == nil && diff == nil && output.isEmpty }

  /// 每段（命令、改动、输出）至多 40 行、8000 个字符、UTF-8 24KB。字节另设上限：一个字符可以带任意多个组合符，只按字符数截，一份能过 1MB；
  /// 正常内容碰不到它（8000 个中文字 24000 字节）。存成 JSON 时只有 ASCII 会转义、一个至多 6 字节，所以一份至多约
  /// 3 ×（8000 × 6 + 24KB）≈ 213KB，单独一份不过 `ChatMessage.Tools.detailBudget`。
  public func fitted() -> ToolCallDetail {
    let lines = 40, width = 8_000, bytes = 24 * 1024
    func head(_ text: String) -> String {
      let rows = text.split(separator: "\n", omittingEmptySubsequences: false)
      let kept = Self.clip(String(rows.prefix(lines).joined(separator: "\n").prefix(width)), bytes: bytes, tail: false)
      return rows.count > lines || kept.count < text.count ? kept + "\n…" : text
    }
    let output = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let rows = output.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    let tail = Self.clip(String(rows.suffix(width)), bytes: bytes, tail: true)
    return ToolCallDetail(command: command.map(head), diff: diff.map(head), output: tail, clipped: clipped || tail.count < output.count)
  }

  /// 按 UTF-8 至多 `bytes` 字节、在字符边界上截；`tail` 留后面的
  private static func clip(_ text: String, bytes: Int, tail: Bool) -> String {
    guard text.utf8.count > bytes else { return text }
    var used = 0
    func fits(_ character: Character) -> Bool {
      used += character.utf8.count
      return used <= bytes
    }
    return tail ? String(text.reversed().prefix(while: fits).reversed()) : String(text.prefix(while: fits))
  }
}
