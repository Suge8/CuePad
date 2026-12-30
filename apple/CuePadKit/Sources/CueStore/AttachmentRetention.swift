import Foundation

/// 发给会话与 Cue 的附件留多久，从最后一次发它算起；灵感、任务与还留着的会话里的不看它（`referencedAttachments`）。
/// 从短到长，设置里的菜单照这个排。整个账号一份（`Mark.attachmentRetention`）：清掉一份附件是所有设备上一起没。
public enum AttachmentRetention: Int, CaseIterable, Sendable {
  case week = 7
  case month = 30
  case quarter = 90
  case year = 365
  case forever = 0

  static let standard = month
  static let shortest = allCases[0]

  /// 最后一次发它不晚于这一刻的到期了。
  func cutoff(at now: Date) -> Date { self == .forever ? .distantPast : now.addingTimeInterval(-Double(rawValue) * 86_400) }
}

extension CueStore {
  /// 没选过是 `standard`。更新的版本写了这版不认识的一档时算一直留着：宁可多留，不按旧的一档删。
  public func attachmentRetention() throws -> AttachmentRetention {
    let prefix = Mark.attachmentRetentionPrefix
    let kind = try db.first("SELECT kind FROM marks WHERE kind LIKE '\(prefix)%' ORDER BY modifiedAt DESC LIMIT 1") { $0.text(0) }
    guard let kind else { return .standard }
    return Int(kind.dropFirst(prefix.count)).flatMap(AttachmentRetention.init) ?? .forever
  }

  public func setAttachmentRetention(_ retention: AttachmentRetention) throws {
    try write {
      guard try attachmentRetention() != retention else { return }
      try putMark(.attachmentRetention(retention), at: stamp)
    }
  }

  /// 到期清掉了，不会再来：记录没了，最后一次发它也早过最短的一档。不看此刻选的是哪一档：清掉之后改成留得更久，它也回不来。
  package func isCleanedAttachment(_ key: String) throws -> Bool {
    guard try !hasAttachment(key) else { return false }
    let sent = try db.first(
      """
      SELECT MAX(at) FROM (
        SELECT sentAt AS at FROM sendRecords WHERE instr(content, ?1) > 0 UNION ALL SELECT createdAt FROM cueMessages WHERE instr(text, ?1) > 0)
      """, [key]) { $0.dateOrNil(0) }
    guard let sent = sent ?? nil else { return false }
    return sent <= AttachmentRetention.shortest.cutoff(at: timing.now())
  }
}
