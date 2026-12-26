import Foundation

public struct SessionBindingRevision: Equatable, Sendable, StoredJSON, Comparable {
  let generation: Int
  let explicit: Bool
  let id: UUID
  /// 什么时候改的（绑、解绑、拖回待办、带着卡说话）；旧版本写的没有
  let at: Date?
  var fulfilled: Bool
  /// 请求的话里带着的是卡上正文的哪一版（`Card.version(leading:)`），没带着就没有
  var handed: String?

  init(after previous: Self?, explicit: Bool, at: Date) {
    generation = (previous?.generation ?? 0) + 1
    self.explicit = explicit
    self.at = at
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
    let now = stamp
    let revision = SessionBindingRevision(after: previous, explicit: explicit, at: now)
    try db.run("UPDATE cards SET sessionBindingRevision = ?, modifiedAt = ? WHERE id = ?", [revision.stored, now, card])
    return revision
  }

  enum SessionBindingDisposition {
    case awaitingCard, applicable, settled
  }

  func sessionBindingDisposition(_ request: DeliveryRequest) throws -> SessionBindingDisposition {
    guard let id = request.cardID, let revision = request.sessionBindingRevision else { return .settled }
    guard let card = try find(Card.self, id) else { return .awaitingCard }
    guard card.deletedAt == nil else { return .settled }
    // 请求写下之后有了子任务：先挂到任务上，再由 `settle` 交给手上那一步。那一步有自己的会话、或他在它上面明说过解了绑的，各归各的
    if card.isTask, let home = try find(Card.self, homeLeaf(id)), home.id != id,
      try hasSessionOfItsOwn(home) || home.sessionBindingRevision?.explicit == true { return .settled }
    guard let current = card.sessionBindingRevision else { return .awaitingCard }
    if current.id == revision.id { return current.fulfilled ? .settled : .applicable }
    return current > revision ? .settled : .awaitingCard
  }

  /// 这张卡已有会话，或正有请求要给它：此刻这一版绑定还没兑现，写下这一版的那条请求也没有失败。
  func hasSessionOfItsOwn(_ card: Card) throws -> Bool {
    if card.piSessionID != nil { return true }
    guard card.sessionBindingRevision?.fulfilled == false else { return false }
    return try db.first(
      "SELECT 1 FROM deliveryRequests WHERE cardID = ? AND status != '\(DeliveryStatus.failed.rawValue)' AND \(Self.bindingCurrent("deliveryRequests"))", [card.id]
    ) { _ in true } ?? false
  }

  func acceptsSessionBinding(_ request: DeliveryRequest) throws -> Bool {
    try sessionBindingDisposition(request) == .applicable
  }

  /// 真冲突（本机对这张卡有还没推出去的改动）时，一边是删掉、自己没内容的卡，另一边留着、自己有内容（正文、置顶），而且这一边真的改过它
  /// （本机的：`contentChangedHere`；对端的：`contentChangedThere`），或本机给它挂了还没推上去的 Cue 定时（`scheduledHere`）：
  /// 有内容的赢，不删，与谁后写无关。删的那台按它当时的数据判"空"（自动收空任务），另一台随后起的名字、置顶不该被盖掉；有内容的那台推上去时
  /// 冲突，在它那里赢、带着更新的修改时间推回去。另一边只是还留着旧内容（只调过顺序、换过项目、标过完成、绑过会话、在下面加了一步）照常后写的赢：
  /// 别处先清空再删掉的就是删了，下面的一步提到上层（`liftStepsOfDeletedParents`）。对端挂的定时另走一条通道，见 `restoreEmptiedParents`。
  func keepingContent(local: SyncRow, remote: SyncRow) throws -> SyncRow? {
    func deleted(_ row: SyncRow) -> Bool { (row.fields["deletedAt"] ?? .null) != .null }
    if deleted(local), try !hasOwnContent(local), !deleted(remote), try hasOwnContent(remote), try contentChangedThere(remote) { return remote }
    if deleted(remote), try !hasOwnContent(remote), !deleted(local), try keepsOwnEdit(local) { return local }
    return nil
  }

  /// 同步来的删除（服务器上这张卡没了：别处清除了它）遇到本机有没推出去的内容改动（`keepsOwnEdit`）、卡还在：不删，
  /// 丢掉它的同步记录，当新记录重推。与本机先推的那一种先后结果一样（服务器回"已没有"，同样当新记录存回）。对所有卡一样。
  func keepsAgainstRemoteDelete(_ id: String) throws -> Bool {
    guard let local = try readSyncRow(.cards, id), (local.fields["deletedAt"] ?? .null) == .null, try keepsOwnEdit(local) else { return false }
    try db.run("DELETE FROM syncRecords WHERE recordName = ?", [id])
    // 增量推送只取上次推完之后本机写过的行；只挂了定时的那台没写过这张卡，不刷一下它要等下次全量扫描（App 重启）才推出去
    try db.run("UPDATE cards SET modifiedAt = ? WHERE id = ?", [stamp, id])
    return true
  }

  private func keepsOwnEdit(_ local: SyncRow) throws -> Bool {
    try hasOwnContent(local) && contentChangedHere(local) || scheduledHere(local.id)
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
