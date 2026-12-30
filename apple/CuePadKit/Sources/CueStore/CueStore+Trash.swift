import CueText
import Foundation

extension CueStore {
  @discardableResult
  public func trashCard(_ id: UUID) throws -> CardChange? { try trashCards([id]).first }

  /// `stoppingBusy`：他在界面上删、在"Agent 还在做"那一问里确认过的，还没停下的会话当场点名结束；别处删的（同步来的、命令行）等这一轮做完。
  @discardableResult
  public func trashCards(_ ids: [UUID], stoppingBusy: Bool = false) throws -> [CardChange] {
    try write {
      let now = stamp
      let losing = stoppingBusy ? try sessionsLosing(toTrash: ids) : []
      let changes = try ids.compactMap { id -> CardChange? in
        guard let card = try find(Card.self, id), card.deletedAt == nil else { return nil }
        return try trashRow(card, at: now)
      }
      for session in losing {
        _ = try requestControl(
          .end, of: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID), on: session.hostID, cue: false,
          content: DeliveryRequest.EndKind.explicit.stored)
      }
      return changes
    }
  }

  /// 删掉这几件之后手上没有别的事、此刻还没停下（在干活或在问你，或它叫来的帮手还没做完）的会话：界面先问一句，确认了随删除当场结束，帮手随它停。
  public func sessionsLosing(toTrash ids: [UUID]) throws -> [SessionState] {
    let list = Self.idList(ids)
    let sessions = try db.query(
      """
      SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND id IN (SELECT value FROM json_each(?1)) AND \(Self.taskOpen)
        AND NOT EXISTS (SELECT 1 FROM cards c WHERE c.piSessionID = cards.piSessionID AND c.id NOT IN (SELECT value FROM json_each(?1)) AND \(Self.taskOpen))
      """, [list]) { $0.text(0) }
    return try sessionStates(sessions).values
      .filter { try $0.state.known?.hasPendingWork == true || placedCalls(by: $0.sessionID).contains(where: \.isOpen) }.sorted { $0.sessionID < $1.sessionID }
  }

  @discardableResult
  func trashRow(_ card: Card, at now: Date) throws -> CardChange {
    let lifted = try liftChildren(of: card, at: now)
    try db.run("UPDATE cards SET deletedAt = ?1, modifiedAt = ?1 WHERE id = ?2", [now, card.id])
    try withdrawUnclaimedLaunches(of: card.id)
    let schedules = try endCueSchedules(onTasksIn: "SELECT ?2", card.id, at: now)
    if let parent = card.parentID { try settle(around: [parent]) }
    return .trash(id: card.id, lifted: lifted, schedules: schedules)
  }

  public func restoreCard(_ id: UUID) throws {
    try write { try restoreRow(id) }
  }

  private func restoreRow(_ id: UUID) throws {
    try db.run(
      """
      UPDATE cards SET deletedAt = NULL, modifiedAt = ?,
        projectID = CASE WHEN projectID IN (SELECT id FROM projects WHERE deletedAt IS NOT NULL)
                         THEN ? ELSE projectID END
      WHERE id = ?
      """, [stamp, Project.defaultID, id])
    if let parent = try find(Card.self, id)?.parentID { try settle(around: [parent]) }
  }

  public func undo(_ change: CardChange) throws { try undo([change]) }

  public func undo(_ changes: [CardChange]) throws {
    try write { for change in changes.reversed() { try undoRow(change) } }
  }

  /// 撤回一批移动：有一条已不在移过去的地方（又挪过、删了）就都不动。
  public func undo(_ changes: [CardChange], of ids: [UUID], stillIn slot: CardSlot) throws {
    try write {
      for id in ids {
        guard let current = try link(of: id), try position(of: id, current).slot == slot else { throw CueStoreError.changedSinceUndo }
      }
      for change in changes.reversed() { try undoRow(change) }
    }
  }

  public func undo(_ change: CardChange, of id: UUID, stillAt slot: CardSlot, after previous: UUID?) throws {
    try write {
      guard let current = try link(of: id), try position(of: id, current) == (slot, previous) else { throw CueStoreError.changedSinceUndo }
      try undoRow(change)
    }
  }

  private func undoRow(_ change: CardChange) throws {
    switch change {
    case .trash(let id, let lifted, let schedules):
      let left = try find(Card.self, id).map { CardLinks.Link(parent: $0.parentID, project: $0.projectID, isTask: $0.isTask) }
      try restoreRow(id)
      try adopt(lifted, by: id, from: left)
      try revive(schedules)
    case .archive(let id, let time, let schedules):
      guard try find(Card.self, id)?.archivedAt == time else { return }
      try unarchiveRow(id, archivedAt: time)
      try revive(schedules)
    case .move(let id, let slot, let after):
      let survivor = try after.flatMap { try find(Card.self, $0)?.id }
      try relocate(id, to: slot, after: survivor)
    case .merge(let idea, let task, let body, let modifiedAt):
      guard let current = try find(Card.self, task), current.modifiedAt == modifiedAt else { throw CueStoreError.changedSinceUndo }
      try db.run("UPDATE cards SET body = ?, modifiedAt = ? WHERE id = ?", [body, stamp, task])
      try restoreRow(idea)
    case .spawn(let idea, let task, let modifiedAt):
      if let card = try find(Card.self, task), card.deletedAt == nil {
        guard card.modifiedAt == modifiedAt else { throw CueStoreError.changedSinceUndo }
        _ = try trashRow(card, at: stamp)
      }
      try restoreRow(idea)
    case .folder(let id): _ = try purgeCards(where: "id = ?", [id])
    case .shelve(let id, let started):
      guard let card = try find(Card.self, id), card.status == .todo, card.archivedAt == nil, card.deletedAt == nil else { throw CueStoreError.changedSinceUndo }
      for (task, time) in started {
        try db.run("UPDATE cards SET startedAt = ?, modifiedAt = ? WHERE id = ? AND startedAt IS NULL AND completedAt IS NULL AND deletedAt IS NULL", [time, stamp, task])
      }
    }
  }

  private func adopt(_ children: [UUID], by parent: UUID, from left: CardLinks.Link?) throws {
    guard let left else { return }
    var previous: UUID?
    for child in children {
      guard let now = try link(of: child), now.parent == left.parent, now.project == left.project else { continue }
      try relocate(child, to: .under(parent), after: previous)
      previous = child
    }
  }

  public func dropIfBlank(_ id: UUID) throws {
    try write {
      guard let card = try find(Card.self, id), !card.isTask, card.isBlank else { return }
      _ = try purgeCards(where: "id = ?", [id])
    }
  }

  /// 宿主清掉进回收站超过 `collectedEmptyLifetime` 的空任务（`collectedEmptyTask`）。之后还有设备带着对它的改动回来，按同步当成新记录存回，不丢。
  public func purgeCollectedEmptyTasks() throws {
    guard host != nil else { return }
    try write {
      _ = try purgeCards(
        where: "deletedAt IS NOT NULL AND deletedAt < ? AND \(Self.collectedEmptyTask("cards"))", [timing.now().addingTimeInterval(-Self.collectedEmptyLifetime)])
    }
  }

  public func purgeCard(_ id: UUID) throws {
    try removingFiles { try write { try reclaimAttachments(purgeCards(where: "id = ?", [id])) } }
  }

  /// 清空回收站：清的是列表里看得见的（`trashedCards`）与删掉的项目里的卡；宿主自动收的空任务不在列表里，不随它清。
  public func emptyTrash() throws {
    try removingFiles { try write {
      let orphaned = try purgeCards(
        where: "(deletedAt IS NOT NULL AND NOT \(Self.collectedEmptyTask("cards"))) OR projectID IN (SELECT id FROM projects WHERE deletedAt IS NOT NULL)")
      try dropProjects(db.query("SELECT id FROM projects WHERE deletedAt IS NOT NULL") { $0.uuid(0) })
      return try reclaimAttachments(orphaned)
    } }
  }

  func purgeCards(where condition: String, _ arguments: [any SQLBindable] = []) throws -> Set<String> {
    let ids = "SELECT id FROM cards WHERE \(condition)"
    let bodies = try db.query("SELECT body FROM cards WHERE \(condition)", arguments) { $0.text(0) }
    let referenced = Set(bodies.flatMap(CueFormat.attachmentKeys(in:)))
    try db.run("UPDATE sendRecords SET cardID = NULL, modifiedAt = ? WHERE cardID IN (\(ids))", [stamp] + arguments)
    try releaseDeliveryBindings(of: db.query(ids, arguments) { $0.uuid(0) })
    try db.run("DELETE FROM cards WHERE \(condition)", arguments)
    return referenced
  }

  func reclaimAttachments(_ candidates: Set<String>) throws -> [String] {
    guard !candidates.isEmpty else { return [] }
    var reclaimed: [String] = []
    for key in candidates.subtracting(try referencedAttachments()).sorted() {
      guard let parts = AttachmentKey.parts(key) else { continue }
      try db.run("DELETE FROM attachments WHERE hash = ? AND format = ?", [parts.hash, parts.format])
      reclaimed.append(key)
    }
    return reclaimed
  }

  static let userAttachments = "role = '\(ChatRole.user.rawValue)' AND instr(text, ?1) > 0"

  static let toolImages = "tools IS NOT NULL AND instr(tools, ?1) > 0"

  func removingFiles(_ body: () throws -> [String]) throws {
    let keys = try body()
    guard !keys.isEmpty else { return }
    var failed: [String] = []
    _ = try reclaimFiles(candidates: { Set(keys) }) { key, _ in failed.append(key) }
    if !failed.isEmpty { throw CueStoreError.attachmentFilesNotRemoved(failed) }
  }
}
