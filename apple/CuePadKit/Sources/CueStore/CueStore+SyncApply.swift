import CueText
import Foundation

extension CueStore {
  /// `filling`：本机上次拉取时还不认得的列，按表。本机这几列为空、服务器上有值的，落库前先取服务器的：本机的空是没拉到，不是改出来的，
  /// 本机这一版胜出时也不该拿它盖掉别台写的。
  package func applyRemote(_ changes: [RemoteChange], filling: [Table: Set<String>] = [:]) throws -> [RemoteFailure] {
    var failures: [RemoteFailure] = []
    var removedKeys: [String] = []
    try write {
      let arriving = try newContentRows(among: changes)
      for change in changes {
        try db.exec("SAVEPOINT remote")
        do {
          if let key = try apply(change, filling: filling) { removedKeys.append(key) }
          try db.exec("RELEASE remote")
        } catch let error as SQLiteError where error.isTransient {
          throw error
        } catch CueStoreError.readOnlyLibrary {
          throw CueStoreError.readOnlyLibrary
        } catch {
          try db.exec("ROLLBACK TO remote")
          try db.exec("RELEASE remote")
          failures.append(RemoteFailure(recordName: change.key.id, message: "\(error)"))
        }
      }
      try reconcileDeliveryReceipts(changes)
      let cards = Set(changes.compactMap(\.cardID))
      if !arriving.isEmpty { try restoreEmptiedParents(adding: arriving) }
      if !cards.isEmpty {
        try liftStepsOfDeletedParents(touching: cards)
        try repairCardTree(touching: cards)
      }
      if changes.contains(where: \.touchesLaunches) { try claimLaunchedCards() }
      let deliveries = Set(changes.compactMap { change -> UUID? in
        guard case .save(let row, _, _) = change, row.table == .deliveryRequests else { return nil }
        return UUID(uuidString: row.id)
      })
      try reconcileDeliveredCards(cards: cards, deliveries: deliveries)
      try revertFailedLaunches(of: cards)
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

  /// `server`：服务器上现在的那一版（拉到的、或本机推上去被收下的），它的内容记成 `syncedBody`、`syncedPinned`。
  func setMetadata(_ server: SyncRow, _ systemFields: Data, pushed: Int64) throws {
    let content = server.cardContent
    try db.run(
      """
      INSERT INTO syncRecords (recordName, recordType, systemFields, pushedModifiedAt, syncedBody, syncedPinned) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(recordName) DO UPDATE SET systemFields = excluded.systemFields, pushedModifiedAt = excluded.pushedModifiedAt, unseen = NULL,
        syncedBody = excluded.syncedBody, syncedPinned = excluded.syncedPinned
      """, [server.id, server.table.rawValue, SystemFields.pack(systemFields), pushed, content?.body, content?.pinned])
  }

  private func syncedContent(of id: String) throws -> (pushed: Int64?, content: CardContent?)? {
    try db.first("SELECT pushedModifiedAt, syncedBody, syncedPinned FROM syncRecords WHERE recordName = ?", [id]) { row in
      (pushed: row.intOrNil(0), content: row.textOrNil(1).map { CardContent(body: $0, pinned: row.intOrNil(2) == 1) })
    }
  }

  /// 本机真的改过这张卡的内容、还没推出去：它自己的正文、置顶与服务器上那一版（`syncedBody`、`syncedPinned`）不同，或在它下面新建了一步、
  /// 挂了 Cue 定时还没推上去过（子卡与定时是各自的记录，按它们自己有没有推过认）。调顺序、换项目、标完成、绑定或解绑会话这些不算。
  /// 不知道服务器上那一版的（升级那一刻本机还有没推出去的改动的），按整条记录有没有没推出去的改动认。
  func contentChangedHere(_ local: SyncRow) throws -> Bool {
    let known = try syncedContent(of: local.id)
    guard let synced = known?.content else { return known?.pushed.map { local.modifiedAt > $0 } ?? true }
    if local.cardContent != synced { return true }
    let unpushed = "NOT EXISTS (SELECT 1 FROM syncRecords s WHERE s.recordName = x.id AND s.pushedModifiedAt IS NOT NULL)"
    return try db.first(
      """
      SELECT 1 WHERE EXISTS (SELECT 1 FROM cards x WHERE x.parentID = ?1 AND \(unpushed))
        OR EXISTS (SELECT 1 FROM cueLines x WHERE x.taskID = ?1 AND \(Self.scheduled) AND \(unpushed))
      """, [local.id]) { _ in true } ?? false
  }

  /// 服务器上这一版的内容与本机上次知道的（`syncedBody`、`syncedPinned`）不同：别处真的改过内容。不知道上次的当改过。
  func contentChangedThere(_ remote: SyncRow) throws -> Bool {
    guard let synced = try syncedContent(of: remote.id)?.content else { return true }
    return remote.cardContent != synced
  }

  private func fill(_ columns: Set<String>, from remote: SyncRow) throws {
    let given = columns.sorted().filter { (remote.fields[$0] ?? .null) != .null }
    guard !given.isEmpty else { return }
    try copyingRemote {
      try db.run(
        "UPDATE \(remote.table.rawValue) SET \(given.map { "\($0) = COALESCE(\($0), ?)" }.joined(separator: ", ")) WHERE id = ?",
        given.map { remote.fields[$0] ?? .null } + [.text(remote.id)])
    }
  }

  private func overwrite(_ row: SyncRow) throws {
    let columns = row.table.columns
    try copyingRemote { try db.run(Self.upsertSQL(row.table, columns), columns.map { row.fields[$0] ?? .null }) }
  }

  private func apply(_ change: RemoteChange, filling: [Table: Set<String>]) throws -> String? {
    switch change {
    case .delete(let key):
      if key.table == .cards, try keepsAgainstRemoteDelete(key.id) { return nil }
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
      let filling = filling[remote.table] ?? []
      if remote.table == .deliveryRequests {
        try applyIncomingDelivery(remote, systemFields: systemFields, serverAt: serverAt, filling: filling)
      } else {
        try applyVersion(remote, systemFields, filling: filling)
      }
      return nil
    }
  }

  func applyVersion(_ remote: SyncRow, _ systemFields: Data, filling: Set<String>) throws {
    let digest = try remote.digest()
    var remote = remote
    if Table.notifyFlagged.contains(remote.table) { remote.fields["notify"] = .null }
    if remote.table == .piSessionStates, (remote.fields["agent"] ?? .null) == .null { remote.fields["agent"] = .text(AgentKind.pi.rawValue) }
    try fill(filling, from: remote)
    let table = remote.table
    let pushed = try db.first("SELECT pushedModifiedAt FROM syncRecords WHERE recordName = ?", [remote.id]) { $0.intOrNil(0) } ?? nil
    let sent = try sentDigests(of: remote.id)
    if sent.contains(digest) {
      try confirmSent(table, remote.id, digest: digest, among: sent)
      if remote.modifiedAt > (pushed ?? .min) { try setMetadata(remote, systemFields, pushed: remote.modifiedAt) }
      return
    }
    guard let local = try readSyncRow(table, remote.id) else {
      // 本机推过或发出过、又已删掉：别处在服务器上那一版之上改的，删接着发出去盖掉它。
      if pushed != nil || !sent.isEmpty { return try setMetadata(remote, systemFields, pushed: remote.modifiedAt) }
      try overwrite(remote)
      try markArrived(table, remote.id)
      try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
      return
    }

    if table == .deliveryRequests, let repaired = DeliveryRequest.mergingProgress(local: local, remote: remote) {
      try overwrite(repaired)
      try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
      return
    }

    let unpushed = pushed.map { local.modifiedAt > $0 } ?? true
    if table == .cards {
      let newer = remote.modifiedAt >= local.modifiedAt || !unpushed ? remote : local
      let content = unpushed ? try keepingContent(local: local, remote: remote) : nil
      let winner = content ?? newer
      var merged = Self.mergingSessionBinding(local: local, remote: remote, into: winner)
      if merged != newer || content != nil {
        if content == nil { try keepLosingEdit(local: local, remote: remote, remoteWins: winner == remote) }
        if merged != remote { merged.fields["modifiedAt"] = .int(max(local.modifiedAt, remote.modifiedAt) + 1) }
        try overwrite(merged)
        try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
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
        try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
        return
      }
    }

    guard unpushed else {
      try overwrite(remote)
      try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
      return
    }

    // 服务器上这版不比已知的新（删后被旧版重建、对方时钟慢）：本机照样胜出，但要换上它的系统字段，否则推送永远以版本冲突被拒。
    if let pushed, remote.modifiedAt <= pushed { return try setMetadata(remote, systemFields, pushed: pushed) }

    let remoteWins = remote.modifiedAt >= local.modifiedAt
    if table == .cards { try keepLosingEdit(local: local, remote: remote, remoteWins: remoteWins) }
    if remoteWins {
      try overwrite(remote)
      try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
    } else {
      // 本机版本留下并继续待推送，但要带上服务器最新的系统字段，否则推送会再次冲突；
      // 记下已比过的服务器版本，同一版再到（重复投递、下一次推送又冲突）就不再比、不再多留一份冲突副本。
      try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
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

  /// 这批里本机原来没有的卡与 Cue 记忆（对端新建的）。
  private func newContentRows(among changes: [RemoteChange]) throws -> Set<UUID> {
    let saved = changes.compactMap { change -> UUID? in
      guard case .save(let row, _, _) = change, row.table == .cards || row.table == .cueLines else { return nil }
      return UUID(uuidString: row.id)
    }
    guard !saved.isEmpty else { return [] }
    let known = try db.query(
      "SELECT id FROM cards WHERE id IN (SELECT value FROM json_each(?1)) UNION SELECT id FROM cueLines WHERE id IN (SELECT value FROM json_each(?1))",
      [Self.idList(saved)]) { $0.uuid(0) }
    return Set(saved).subtracting(known)
  }

  /// 一边删了空卡（按它当时的数据判空）、另一边同时在它下面新建了一步或挂了 Cue 定时（`arriving`：本机原来没有的）：内容赢（`hasContent`），
  /// 删掉的那件回来，那一步留在它下面、定时接着挂着（同 `keepingContent`）。它自己有内容的（他删的有名任务）不在此列；
  /// 本机已有的子卡被别处改了不算（他删掉一件没写标题、带一步的任务，另一台随后改那一步，删掉的不回来）。
  private func restoreEmptiedParents(adding arriving: Set<UUID>) throws {
    try db.run(
      """
      UPDATE cards SET deletedAt = NULL, modifiedAt = ?1
      WHERE deletedAt IS NOT NULL AND todoAt IS NOT NULL AND NOT \(Self.ownContent(body: "body", pinned: "isPinned"))
        AND (id IN (SELECT parentID FROM cards WHERE deletedAt IS NULL AND id IN (SELECT value FROM json_each(?2)))
          OR id IN (SELECT taskID FROM cueLines WHERE \(Self.scheduled) AND id IN (SELECT value FROM json_each(?2))))
      """, [stamp, Self.idList(arriving)])
  }

  /// 同步来的一步仍挂在删掉的父任务下（删父任务时它被提到上层，另一台同时改了它、那一版还指着父任务，后写的赢；或对端在它下面新建、
  /// 父任务自己有内容不救）：在本机再提一次、推出去（`liftChildren`，同删父任务时那样），让服务器上的树与删除一致。不然从没见过这两条的设备
  /// （新装的、离线很久的）第一次同步时把它当"对端新建的"，救回删掉的父任务（`restoreEmptiedParents`）。几台各写一次是同一个结果。
  private func liftStepsOfDeletedParents(touching cards: Set<UUID>) throws {
    let parents = try select(
      Card.self,
      where: """
        deletedAt IS NOT NULL AND id IN (
          SELECT parentID FROM cards WHERE id IN (SELECT value FROM json_each(?)) AND deletedAt IS NULL AND parentID IS NOT NULL)
        """, [Self.idList(cards)], orderBy: "id")
    for parent in parents { _ = try liftChildren(of: parent, at: stamp) }
  }

  private func repairCardTree(touching changed: Set<UUID>) throws {
    try apply(try CardLinks(db).repairs(touching: changed))
  }

  /// 后写的赢、两边正文不同时，输的那一边真的改过内容（本机的：`contentChangedHere`；拉到的：`contentChangedThere`，与"有内容的赢"同一个认法）
  /// 才给它留一份冲突副本（"两个版本"）；只拿着旧内容的那一边（只调过顺序、换过项目、标过完成）没有东西会丢。
  private func keepLosingEdit(local: SyncRow, remote: SyncRow, remoteWins: Bool) throws {
    guard let localBody = local.text("body"), let remoteBody = remote.text("body"), localBody != remoteBody,
      try remoteWins ? contentChangedHere(local) : contentChangedThere(remote) else { return }
    try insertConflictCopy(of: remoteWins ? local : remote, keeping: remoteWins ? remote : local)
  }

  private func insertConflictCopy(of loser: SyncRow, keeping winner: SyncRow) throws {
    let id = Self.conflictCopyID(of: winner.id, body: loser.text("body") ?? "")
    guard try db.first("SELECT 1 FROM cards WHERE id = ?", [id], { _ in true }) == nil else { return }
    let first = try db.first("SELECT MIN(sortKey) FROM cards WHERE projectID = ?", [winner.fields["projectID"] ?? .null]) { $0.textOrNil(0) } ?? nil
    let now = stamp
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
}
