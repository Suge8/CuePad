import CueText
import Foundation

extension CueStore {
  package func applyRemote(_ changes: [RemoteChange]) throws -> [RemoteFailure] {
    var failures: [RemoteFailure] = []
    var removedKeys: [String] = []
    try write {
      for change in changes {
        try db.exec("SAVEPOINT remote")
        do {
          if let key = try apply(change) { removedKeys.append(key) }
          try db.exec("RELEASE remote")
        } catch let error as SQLiteError where error.isTransient {
          throw error
        } catch CueStoreError.readOnlyLibrary {
          throw CueStoreError.readOnlyLibrary
        } catch {
          try db.exec("ROLLBACK TO remote")
          try db.exec("RELEASE remote")
          failures.append(RemoteFailure(recordName: change.recordName, message: "\(error)"))
        }
      }
      try reconcileDeliveryReceipts(changes)
      let cards = Set(changes.compactMap(\.cardID))
      if !cards.isEmpty { try repairCardTree(touching: cards) }
      if changes.contains(where: \.touchesLaunches) { try claimLaunchedCards() }
      let deliveries = Set(changes.compactMap { change -> UUID? in
        guard case .save(let row, _, _) = change, row.table == .deliveryRequests else { return nil }
        return UUID(uuidString: row.id)
      })
      try reconcileDeliveredCards(cards: cards, deliveries: deliveries)
    }
    return failures + (try removeFiles(of: removedKeys))
  }

  func readSyncRow(_ table: Table, _ id: String) throws -> SyncRow? {
    let columns = table.columns
    return try db.first(
      "SELECT \(columns.joined(separator: ", ")) FROM \(table.rawValue) WHERE id = ?", [id]
    ) { row in
      SyncRow(table: table, fields: Dictionary(uniqueKeysWithValues: columns.enumerated().map { ($1, row.value(Int32($0))) }))
    }
  }

  func setMetadata(_ table: Table, _ id: String, _ systemFields: Data, pushed: Int64) throws {
    try db.run(
      """
      INSERT INTO syncRecords (recordName, recordType, systemFields, pushedModifiedAt) VALUES (?, ?, ?, ?)
      ON CONFLICT(recordName) DO UPDATE SET systemFields = excluded.systemFields, pushedModifiedAt = excluded.pushedModifiedAt
      """, [id, table.rawValue, SystemFields.pack(systemFields), pushed])
  }

  private func overwrite(_ row: SyncRow) throws {
    let columns = row.table.columns
    try copyingRemote { try db.run(Self.upsertSQL(row.table, columns), columns.map { row.fields[$0] ?? .null }) }
  }

  private func apply(_ change: RemoteChange) throws -> String? {
    switch change {
    case .delete(let key):
      var attachment: String?
      if key.table == .attachments {
        attachment = try db.first("SELECT hash, format FROM attachments WHERE id = ?", [key.id]) { AttachmentKey.make(hash: $0.text(0), format: $0.text(1)) }
      }
      if key.table == .cards, let id = UUID(uuidString: key.id) { try releaseDeliveryBindings(of: [id]) }
      if key.table == .projects, let id = UUID(uuidString: key.id) { try dropProjects([id]) }
      try db.run("DELETE FROM \(key.table.rawValue) WHERE id = ?", [key.id])
      try db.run("DELETE FROM syncRecords WHERE recordName = ?", [key.id])
      return attachment
    case .save(let remote, let systemFields, let serverAt):
      try applySave(remote, systemFields, serverAt: serverAt)
      return nil
    }
  }

  private func applySave(_ remote: SyncRow, _ systemFields: Data, serverAt: Date?) throws {
    if remote.table == .deliveryRequests {
      try applyIncomingDelivery(remote, systemFields: systemFields, serverAt: serverAt)
    } else {
      try applyVersion(remote, systemFields)
    }
  }

  func applyVersion(_ remote: SyncRow, _ systemFields: Data) throws {
    var remote = remote
    if Table.notifyFlagged.contains(remote.table) { remote.fields["notify"] = .null }
    if remote.table == .piSessionStates, (remote.fields["agent"] ?? .null) == .null { remote.fields["agent"] = .text(AgentKind.pi.rawValue) }
    let table = remote.table
    let (pushed, sent) = try db.first("SELECT pushedModifiedAt, sentModifiedAt FROM syncRecords WHERE recordName = ?", [remote.id]) {
      ($0.intOrNil(0), $0.intOrNil(1))
    } ?? (nil, nil)
    let local = try readSyncRow(table, remote.id)
    // 时间戳相同不等于是本机发的那版：两台设备从同一版各改一次，钟都比那一版的作者慢时都记成那一版 + 1。本机没再改过时按内容认；
    // 改过了就认不出了，当作本机的回声，本机这版接着胜出。
    if let sent, remote.modifiedAt == sent, local.map({ $0.modifiedAt > sent || $0.sameContent(as: remote) }) ?? true {
      if remote.modifiedAt > (pushed ?? .min) { try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt) }
      return
    }
    guard let local else {
      if pushed != nil { return }
      // 本机发出过、又已删掉：这是删之前发出去的某一版到了服务器（`sentModifiedAt` 只记最早一次没确认的发送，认不全较新的回声），记下它在服务器上，删接着发出去。
      if sent != nil { return try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt) }
      try overwrite(remote)
      try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
      return
    }

    if table == .deliveryRequests, let repaired = DeliveryRequest.mergingProgress(local: local, remote: remote) {
      try overwrite(repaired)
      try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
      return
    }

    if table == .cards {
      let winner = remote.modifiedAt >= local.modifiedAt || pushed.map({ local.modifiedAt <= $0 }) == true ? remote : local
      var merged = Self.mergingSessionBinding(local: local, remote: remote, into: winner)
      if merged != winner {
        if let localBody = local.text("body"), let remoteBody = remote.text("body"), localBody != remoteBody {
          try insertConflictCopy(of: winner == remote ? local : remote, keeping: winner)
        }
        merged.fields["modifiedAt"] = .int(max(local.modifiedAt, remote.modifiedAt) + 1)
        try overwrite(merged)
        try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
        return
      }
    }
    if table == .piSessionStates {
      let winner = remote.modifiedAt >= local.modifiedAt || pushed.map({ local.modifiedAt <= $0 }) == true ? remote : local
      var merged = winner
      for column in ["createdForTaskID", "restoredAt"] {
        if let kept = [local, remote].lazy.compactMap({ $0.fields[column] }).first(where: { $0 != .null }) { merged.fields[column] = kept }
      }
      if merged != winner {
        merged.fields["modifiedAt"] = .int(max(local.modifiedAt, remote.modifiedAt) + 1)
        try overwrite(merged)
        try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
        return
      }
    }

    let unpushed = pushed.map { local.modifiedAt > $0 } ?? true
    guard unpushed else {
      try overwrite(remote)
      try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
      return
    }

    // 服务器上这版不比已知的新（删后被旧版重建、对方时钟慢）：本机照样胜出，但要换上它的系统字段，否则推送永远以版本冲突被拒。
    if let pushed, remote.modifiedAt <= pushed { return try setMetadata(table, remote.id, systemFields, pushed: pushed) }

    let remoteWins = remote.modifiedAt >= local.modifiedAt
    if table == .cards, let localBody = local.text("body"), let remoteBody = remote.text("body"), localBody != remoteBody {
      try insertConflictCopy(of: remoteWins ? local : remote, keeping: remoteWins ? remote : local)
    }
    if remoteWins {
      try overwrite(remote)
      try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
    } else {
      // 本机版本留下并继续待推送，但要带上服务器最新的系统字段，否则推送会再次冲突；
      // 记下已比过的服务器版本，同一版再到（重复投递、下一次推送又冲突）就不再比、不再多留一份冲突副本。
      try setMetadata(table, remote.id, systemFields, pushed: remote.modifiedAt)
    }
  }

  private func reconcileDeliveryReceipts(_ changes: [RemoteChange]) throws {
    var messageIDs: [String] = [], requestIDs: [String] = [], sessions = Set<String>()
    for change in changes {
      guard case .save(let row, _, _) = change else { continue }
      if row.table == .piMessages { messageIDs.append(row.id) }
      if row.table == .deliveryRequests {
        requestIDs.append(row.id)
        if let session = row.text("targetRef") { sessions.insert(session) }
      }
    }
    guard !messageIDs.isEmpty || !sessions.isEmpty else { return }
    let messages = try select(
      ChatMessage.self,
      where: """
        (id IN (SELECT value FROM json_each(?1)) OR (sessionID IN (SELECT value FROM json_each(?2)) AND deliveryID IN (SELECT value FROM json_each(?3))))
          AND role IN ('user', 'machine') AND deliveryID IS NOT NULL
        """, [JSONColumn.encode(messageIDs), JSONColumn.encode(sessions.sorted()), JSONColumn.encode(requestIDs)])
    for (session, messages) in Dictionary(grouping: messages, by: \.sessionID) {
      try confirmDeliveries(among: Set(messages.compactMap(\.deliveryID)), session: session)
    }
  }

  private func repairCardTree(touching changed: Set<UUID>) throws {
    try apply(try CardLinks(db).repairs(touching: changed))
  }

  /// 同一张卡落败的同一段正文只留一份副本，不论哪台、第几次比出来：副本的 id 由原卡与这段正文定。
  private func insertConflictCopy(of loser: SyncRow, keeping winner: SyncRow) throws {
    let id = DeterministicID.uuid("conflict-copy/\(winner.id)/\(loser.text("body") ?? "")").uuidString.lowercased()
    guard try db.first("SELECT 1 FROM cards WHERE id = ?", [id], { _ in true }) == nil else { return }
    let first = try db.first("SELECT MIN(sortKey) FROM cards WHERE projectID = ?", [winner.fields["projectID"] ?? .null]) { $0.textOrNil(0) } ?? nil
    let now = Date.stamp
    var fields = loser.fields
    fields["id"] = .text(id)
    fields["projectID"] = winner.fields["projectID"] ?? .null
    fields["conflictOf"] = .text(winner.id)
    fields["sortKey"] = .text(SortKey.before(first))
    fields["deletedAt"] = .null
    fields["isPinned"] = .int(0)
    for column in ["parentID", "todoAt", "startedAt", "completedAt", "piSessionID", "formerSessionIDs", "sessionBindingRevision"] { fields[column] = .null }
    fields["createdAt"] = now.sqlValue
    fields["modifiedAt"] = now.sqlValue
    try overwrite(SyncRow(table: .cards, fields: fields))
  }

  private func removeFiles(of keys: [String]) throws -> [RemoteFailure] {
    guard !keys.isEmpty else { return [] }
    var failures: [RemoteFailure] = []
    _ = try reclaimFiles(candidates: { Set(keys) }) { key, error in
      failures.append(RemoteFailure(recordName: key, message: String(localized: "附件文件没能删除：\(String(describing: error))")))
    }
    return failures
  }
}

extension SyncRow {
  /// `notify` 只在发出的那一刻有意义，拉到时已清掉。
  fileprivate func sameContent(as other: SyncRow) -> Bool {
    fields.filter { $0.key != "notify" } == other.fields.filter { $0.key != "notify" }
  }
}

extension RemoteChange {
  fileprivate var touchesLaunches: Bool {
    switch self {
    case .save(let row, _, _): [.piSessionStates, .deliveryRequests, .cards].contains(row.table)
    case .delete: false
    }
  }

  fileprivate var cardID: UUID? {
    switch self {
    case .save(let row, _, _): row.table == .cards ? UUID(uuidString: row.id) : nil
    case .delete(let key): key.table == .cards ? UUID(uuidString: key.id) : nil
    }
  }

  fileprivate var recordName: String {
    switch self {
    case .save(let row, _, _): row.id
    case .delete(let key): key.id
    }
  }
}
