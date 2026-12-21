import Foundation

public struct SessionBindingRevision: Equatable, Sendable, StoredJSON, Comparable {
  let generation: Int
  let explicit: Bool
  let id: UUID
  var fulfilled: Bool

  init(after previous: Self?, explicit: Bool) {
    generation = (previous?.generation ?? 0) + 1
    self.explicit = explicit
    id = UUID()
    fulfilled = explicit
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    if lhs.generation != rhs.generation { return lhs.generation < rhs.generation }
    if lhs.explicit != rhs.explicit { return !lhs.explicit }
    if lhs.id == rhs.id { return !lhs.fulfilled && rhs.fulfilled }
    return lhs.id.uuidString < rhs.id.uuidString
  }
}

extension CueStore {
  func reviseSessionBinding(_ card: UUID, explicit: Bool) throws -> SessionBindingRevision {
    let previous = try find(Card.self, card)?.sessionBindingRevision
    let revision = SessionBindingRevision(after: previous, explicit: explicit)
    try db.run("UPDATE cards SET sessionBindingRevision = ?, modifiedAt = ? WHERE id = ?", [revision.stored, stamp, card])
    return revision
  }

  enum SessionBindingDisposition {
    case awaitingCard, applicable, settled
  }

  func sessionBindingDisposition(_ request: DeliveryRequest) throws -> SessionBindingDisposition {
    guard let id = request.cardID, let revision = request.sessionBindingRevision else { return .settled }
    guard let card = try find(Card.self, id) else { return .awaitingCard }
    guard card.deletedAt == nil else { return .settled }
    if card.isTask, try homeLeaf(id) != id { return .settled }
    guard let current = card.sessionBindingRevision else { return .awaitingCard }
    if current.id == revision.id { return current.fulfilled ? .settled : .applicable }
    return current > revision ? .settled : .awaitingCard
  }

  func acceptsSessionBinding(_ request: DeliveryRequest) throws -> Bool {
    try sessionBindingDisposition(request) == .applicable
  }

  /// 真冲突（本机对这张卡有还没推出去的改动）时，一边是删掉的空卡、另一边留着且有内容（`hasContent`：正文、置顶、子卡、定时），
  /// 而且这一边真的改过内容（本机的：`contentChangedHere`；对端的：`contentChangedThere`）：有内容的赢，不删，与谁后写无关。
  /// 删的那台按它当时的数据判"空"（自动收空任务），另一台随后起的名字、置顶不该被盖掉；有内容的那台推上去时冲突，在它那里赢、
  /// 带着更新的修改时间推回去。另一边只是还留着旧内容（只调过顺序、换过项目、标过完成、绑过会话）照常后写的赢：别处先清空再删掉的就是删了。
  /// 删掉的那一版空不空只看它自己的正文、置顶：删的那台删时已把子卡提上去、定时拿掉（`trashRow`），本机库里还挂在它下面的是本机的
  /// （还没推出去的一步、定时），不是那一版的。子卡与定时另走一条通道，那一半见 `restoreEmptiedParents`。
  func keepingContent(local: SyncRow, remote: SyncRow) throws -> SyncRow? {
    func deleted(_ row: SyncRow) -> Bool { (row.fields["deletedAt"] ?? .null) != .null }
    if deleted(local), try !hasOwnContent(local), !deleted(remote), try hasContent(remote), try contentChangedThere(remote) { return remote }
    if deleted(remote), try !hasOwnContent(remote), !deleted(local), try hasContent(local), try contentChangedHere(local) { return local }
    return nil
  }

  /// 同步来的删除（服务器上这张卡没了：别处清除了它）遇到本机有没推出去的内容改动（`contentChangedHere`）、卡还在且有内容：不删，
  /// 丢掉它的同步记录，当新记录重推。与本机先推的那一种先后结果一样（服务器回"已没有"，同样当新记录存回）。对所有卡一样。
  func keepsAgainstRemoteDelete(_ id: String) throws -> Bool {
    guard let local = try readSyncRow(.cards, id), (local.fields["deletedAt"] ?? .null) == .null, try hasContent(local),
      try contentChangedHere(local) else { return false }
    try db.run("DELETE FROM syncRecords WHERE recordName = ?", [id])
    return true
  }

  /// 这一版的卡有没有内容（`hasContent`）：子卡与定时看本机库里挂着它的。
  private func hasContent(_ row: SyncRow) throws -> Bool {
    try db.first(
      "SELECT \(Self.hasContent(id: "?1", body: "?2", pinned: "?3"))", [SQLValue.text(row.id), row.fields["body"] ?? .null, row.fields["isPinned"] ?? .null]
    ) { $0.int(0) == 1 } ?? false
  }

  /// 这一版自己的正文、置顶有没有内容（`ownContent`）。
  private func hasOwnContent(_ row: SyncRow) throws -> Bool {
    try db.first("SELECT \(Self.ownContent(body: "?1", pinned: "?2"))", [row.fields["body"] ?? .null, row.fields["isPinned"] ?? .null]) { $0.int(0) == 1 } ?? false
  }

  static func mergingSessionBinding(local: SyncRow, remote: SyncRow, into winner: SyncRow) -> SyncRow {
    let localRevision = local.text("sessionBindingRevision").flatMap(SessionBindingRevision.init(stored:))
    let remoteRevision = remote.text("sessionBindingRevision").flatMap(SessionBindingRevision.init(stored:))
    let binding: SyncRow
    switch (localRevision, remoteRevision) {
    case (let lhs?, let rhs?) where lhs != rhs: binding = lhs > rhs ? local : remote
    case (_?, nil): binding = local
    case (nil, _?): binding = remote
    default: binding = winner
    }
    var merged = winner
    for field in ["piSessionID", "formerSessionIDs", "sessionBindingRevision"] { merged.fields[field] = binding.fields[field] ?? .null }
    return merged
  }
}
