import Foundation

extension CueStore {
  @discardableResult
  public func archive(_ id: UUID) throws -> CardChange {
    try write {
      guard try find(Card.self, id) != nil else { throw CueStoreError.notFound }
      let now = stamp
      return .archive(id: id, at: now, schedules: try setArchived([id], at: now))
    }
  }

  func unarchiveRow(_ id: UUID, archivedAt time: Date) throws {
    try db.run(
      "UPDATE cards SET archivedAt = NULL, modifiedAt = ?1 WHERE id IN (\(Self.subtree(from: "SELECT ?2"))) AND archivedAt = ?3", [stamp, id, time])
  }

  public func unarchive(_ id: UUID) throws {
    try write {
      guard try find(Card.self, id) != nil else { throw CueStoreError.notFound }
      try setArchived([id], at: nil)
    }
  }

  @discardableResult
  func setArchived(_ roots: [UUID], at time: Date?) throws -> [UUID] {
    let now = stamp
    let ended = time == nil ? [] : try endCueSchedules(onTasksIn: Self.subtree(from: "SELECT value FROM json_each(?2)"), Self.idList(roots), at: now)
    try db.run(
      """
      UPDATE cards SET archivedAt = ?1, modifiedAt = ?2
      WHERE id IN (\(Self.subtree(from: "SELECT value FROM json_each(?3)"))) AND (archivedAt IS NULL) = (?1 IS NOT NULL)
      """, [time, now, Self.idList(roots)])
    return ended
  }

  public func setStatus(_ id: UUID, _ mark: TaskMark) throws {
    switch mark {
    case .todo: try write { _ = try applyStatus(id, .todo) }
    case .done: try completeTask(id)
    }
  }

  /// 收回待办：它的会话留着，不再等他。撤销时把各步原来的开工时刻写回去，会话停在哪一问还是哪一问。
  @discardableResult
  public func returnToTodo(_ id: UUID, to slot: CardSlot? = nil, after previous: UUID? = nil) throws -> CardChange {
    try write {
      let started = try db.query(
        "SELECT id, startedAt FROM cards WHERE startedAt IS NOT NULL AND completedAt IS NULL AND id IN (\(Self.subtree(from: "SELECT ?")))", [id]
      ) { ($0.uuid(0), $0.date(1)) }
      try applyStatus(id, .todo)
      if let slot { try relocate(id, to: slot, after: previous) }
      return .shelve(id: id, started: Dictionary(uniqueKeysWithValues: started))
    }
  }

  @discardableResult
  func applyStatus(_ id: UUID, _ mark: TaskMark) throws -> TaskStatus {
    guard let card = try find(Card.self, id) else { throw CueStoreError.notFound }
    guard let current = card.status else { throw CueStoreError.notATask }
    let now = stamp
    switch mark {
    case .todo where current == .todo, .done where current == .done: return current
    case .todo:
      if current == .done { try reopen([id]) }
      let descendants = try db.query("SELECT id FROM cards WHERE id IN (\(Self.subtree(from: "SELECT ?")))", [id]) { $0.uuid(0) }
      for task in descendants { _ = try reviseSessionBinding(task, explicit: true) }
      try db.run(
        """
        UPDATE cards SET startedAt = NULL, modifiedAt = ?1
        WHERE startedAt IS NOT NULL AND completedAt IS NULL AND id IN (\(Self.subtree(from: "SELECT ?2")))
        """, [now, id])
    case .done:
      try db.run(
        """
        UPDATE cards SET completedAt = ?1, modifiedAt = ?1
        WHERE completedAt IS NULL AND todoAt IS NOT NULL AND id IN (\(Self.subtree(from: "SELECT ?2")))
        """, [now, id])
      try endCueSchedules(onTasksIn: Self.subtree(from: "SELECT ?2"), id, at: now)
    }
    return try find(Card.self, id)?.status ?? current
  }

  /// 交到 Agent 手里的那一刻：对会话说起它、为它开会话、挂上会话时记，上级随之开始。
  func beginTask(_ id: UUID, at now: Date) throws {
    let ids = [id] + (try ancestors(of: id))
    try db.run(
      "UPDATE cards SET startedAt = ?1, modifiedAt = ?1 WHERE id IN (SELECT value FROM json_each(?2)) AND todoAt IS NOT NULL AND completedAt IS NULL AND startedAt IS NULL",
      [now, Self.idList(ids)])
  }

}
