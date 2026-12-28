import Foundation

public enum CueLineSource: String, Sendable, CaseIterable {
  case you, cue
}

public struct CueMemoryLine: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var text: String
  /// 他说这条时的原话，从他对 Cue 说的话里摘出
  public var said: String?
  public var pinned: Bool
  public var source: Open<CueLineSource>
  public var remindAt: Date?
  public var repeats: CueRepeat?
  public var task: UUID?
  public var createdAt: Date
  public var modifiedAt: Date
  public var deletedAt: Date?

  public static let maxLength = 200

  /// 全部记忆超过这么多字节，就让 Cue 问他要不要整理
  public static let crowded = 8192

  public static func bytes(_ lines: some Sequence<CueMemoryLine>) -> Int { lines.reduce(0) { $0 + $1.text.utf8.count } }

  public static func fits(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed.count <= maxLength
  }
}

/// 记忆；有 remindAt 的是定时（repeats 是重复规则，`CueRepeat.rule`；taskID 是挂在哪件任务上）
extension CueMemoryLine: Record {
  static let table = Table.cueLines
  static let columns = RecordColumns<CueMemoryLine>(
    .id(\.id), .encrypted("text", \.text), .plain("pinned", \.pinned), .plain("source", \.source), .plain("remindAt", \.remindAt),
    .plain("createdAt", \.createdAt), .plain("modifiedAt", \.modifiedAt), .plain("deletedAt", \.deletedAt), .plain("repeats", \.repeats),
    .plain("taskID", \.task), .encrypted("said", \.said),
  )
  init(row: RecordRow<CueMemoryLine>) {
    self.init(
      id: row[\.id], text: row[\.text], said: row[\.said], pinned: row[\.pinned], source: row[\.source], remindAt: row[\.remindAt], repeats: row[\.repeats],
      task: row[\.task], createdAt: row[\.createdAt], modifiedAt: row[\.modifiedAt], deletedAt: row[\.deletedAt])
  }
}

public struct CueScheduled: Identifiable, Equatable, Sendable {
  public var line: CueMemoryLine
  public var last: Last?

  public var id: UUID { line.id }

  public struct Last: Equatable, Sendable {
    public var due: Date
    public var at: Date

    public init(due: Date, at: Date) {
      self.due = due
      self.at = at
    }

    public var late: Bool { CueFire.late(due, at: at) }
  }
}
