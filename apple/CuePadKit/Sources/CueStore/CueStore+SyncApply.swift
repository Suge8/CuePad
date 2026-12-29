import CueText
import Foundation

extension CueStore {
  /// `filling`：本机上次拉取时还不认得的列，按表。本机这几列为空、服务器上有值的，落库前先取服务器的：本机的空是没拉到，不是改出来的，
  /// 本机这一版胜出时也不该拿它盖掉别台写的。
  package func applyRemote(_ changes: [RemoteChange], filling: [Table: Set<String>] = [:]) throws -> [RemoteFailure] {
    var failures: [RemoteFailure] = []
    var removedKeys: [String] = []
    try write {
      let arriving = try newCueLines(among: changes)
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

  /// 本机真的改过这张卡的内容、还没推出去：它自己的正文、置顶与服务器上那一版（`syncedBody`、`syncedPinned`）不同。在它下面新建的一步
  /// 不算（那一步是单独的记录，父任务删了就提到上层，`liftStepsOfDeletedParents`）；调顺序、换项目、标完成、绑定或解绑会话也不算。
  /// 不知道服务器上那一版的（升级那一刻本机还有没推出去的改动的），按整条记录有没有没推出去的改动认。
  func contentChangedHere(_ local: SyncRow) throws -> Bool {
    let known = try syncedContent(of: local.id)
    guard let synced = known?.content else { return known?.pushed.map { local.modifiedAt > $0 } ?? true }
    return local.cardContent != synced
  }

  /// 本机给这件挂了 Cue 定时、还没推上去过。定时是另一条记录（Cue 记忆行指着任务），算这件的内容（`keepingContent`、`restoreEmptiedParents`）。
  func scheduledHere(_ id: String) throws -> Bool {
    try db.first(
      """
      SELECT 1 FROM cueLines x WHERE x.taskID = ? AND \(Self.scheduled)
        AND NOT EXISTS (SELECT 1 FROM syncRecords s WHERE s.recordName = x.id AND s.pushedModifiedAt IS NOT NULL)
      """, [id]) { _ in true } ?? false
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
      if key.table == .cards, let id = UUID(uuidString: key.id) {
        try releaseDeliveryBindings(of: [id])
        if let card = try find(Card.self, id) { _ = try liftChildren(of: card, at: stamp) }
      }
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
      let body = unpushed && content == nil && remote.modifiedAt > pushed ?? .min ? try mergingBody(local: local, remote: remote) : nil
      if let body {
        merged.fields["body"] = .text(body)
        merged.fields["editedAt"] = .int(max(local.edited, remote.edited))
      }
      if merged != newer || content != nil || body != nil {
        if content == nil, body == nil { try keepLosingEdit(local: local, remote: remote, remoteWins: winner == remote) }
        if merged != remote { merged.fields["modifiedAt"] = .int(max(local.modifiedAt, remote.modifiedAt) + 1) }
        try overwrite(merged)
        try setMetadata(remote, systemFields, pushed: remote.modifiedAt)
        return
      }
    }
    if table == .piSessionStates {
      let winner = remote.modifiedAt >= local.modifiedAt || pushed.map({ local.modifiedAt <= $0 }) == true ? remote : local
      var merged = winner
      for column in ["createdForTaskID", "calledBy", "restoredAt"] {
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

  /// 这批里本机原来没有的 Cue 记忆（对端新建的）。
  private func newCueLines(among changes: [RemoteChange]) throws -> Set<UUID> {
    let saved = changes.compactMap { change -> UUID? in
      guard case .save(let row, _, _) = change, row.table == .cueLines else { return nil }
      return UUID(uuidString: row.id)
    }
    guard !saved.isEmpty else { return [] }
    let known = try db.query("SELECT id FROM cueLines WHERE id IN (SELECT value FROM json_each(?))", [Self.idList(saved)]) { $0.uuid(0) }
    return Set(saved).subtracting(known)
  }

  /// 一边删了自己没内容的任务（按它当时的数据判空）、另一边同时给它挂了 Cue 定时（`arriving`：本机原来没有的）：删掉的那件回来，
  /// 定时接着挂着（同 `keepingContent`）。它自己有内容的（他删的有名任务）不在此列。在它下面新建的一步不救它，提到上层（`liftStepsOfDeletedParents`）。
  private func restoreEmptiedParents(adding arriving: Set<UUID>) throws {
    try db.run(
      """
      UPDATE cards SET deletedAt = NULL, modifiedAt = ?1
      WHERE deletedAt IS NOT NULL AND todoAt IS NOT NULL AND NOT \(Self.ownContent(body: "body", pinned: "isPinned"))
        AND id IN (SELECT taskID FROM cueLines WHERE \(Self.scheduled) AND id IN (SELECT value FROM json_each(?2)))
      """, [stamp, Self.idList(arriving)])
  }

  /// 父任务删了，挂在它下面的一步一律提到上层（`liftChildren`，同删父任务时那样），推出去：同步来的一步还指着删掉的父任务（对端在它下面
  /// 新建的；删时提上去了、另一台同时改了它、那一版还指着父任务），或父任务的删除同步来时本机下面还有一步（本机新建、还没推出去的）。
  /// 父任务被清除（同步来的永久删除）时那一行已不在库里，这里认不出，在删那一行之前先提（`apply` 的 `.delete`）。
  /// 那一步从不丢，删除也算数，谁先上线结果一样；服务器上不留指着删掉的父任务的一步。几台各写一次是同一个结果。
  private func liftStepsOfDeletedParents(touching cards: Set<UUID>) throws {
    let parents = try select(
      Card.self,
      where: """
        deletedAt IS NOT NULL AND id IN (
          SELECT parentID FROM cards WHERE deletedAt IS NULL AND (id IN (SELECT value FROM json_each(?1)) OR parentID IN (SELECT value FROM json_each(?1))))
        """, [Self.idList(cards)], orderBy: "id")
    for parent in parents { _ = try liftChildren(of: parent, at: stamp) }
  }

  private func repairCardTree(touching changed: Set<UUID>) throws {
    try apply(try CardLinks(db).repairs(touching: changed))
  }

  /// 两边从服务器上那一版（`syncedBody`）改来的正文合成一份：改的不是同一处就都要；灵感只有一边改过字（另一边只是挪了地方、置了顶）就用改过的。
  /// 改到了同一处的合不了，照后写的赢、另一份留副本（`keepLosingEdit`）。任务只合两边都改过的：开会话没开成时宿主替他把那句写回正文（`revertLaunch`），
  /// 另一台没动正文、又开了一次的，说的以那一次为准，不能把写回来的那句当成他改的。
  private func mergingBody(local: SyncRow, remote: SyncRow) throws -> String? {
    func none(_ column: String) -> Bool { [local, remote].allSatisfy { ($0.fields[column] ?? .null) == .null } }
    guard let base = try syncedContent(of: local.id)?.content?.body, let mine = local.text("body"), let theirs = remote.text("body"),
      mine != theirs, none("deletedAt"), none("todoAt") || ![mine, theirs].contains(base) else { return nil }
    let merge = TextMerge(base: base, mine: mine, theirs: theirs)
    return merge.parted ? nil : merge.text
  }

  /// 后写的赢、两边正文不同时，输的那一边真的改过它自己的正文、置顶（本机的：`contentChangedHere`；拉到的：`contentChangedThere`）
  /// 才给它留一份冲突副本（"两个版本"）；只拿着旧内容的那一边（只调过顺序、换过项目、标过完成、在下面加了一步）没有东西会丢。
  /// 文件夹的正文只是名字，两边都改了名照后写的，不留副本。
  private func keepLosingEdit(local: SyncRow, remote: SyncRow, remoteWins: Bool) throws {
    guard (local.fields["folderAt"] ?? .null) == .null, let localBody = local.text("body"), let remoteBody = remote.text("body"), localBody != remoteBody,
      try remoteWins ? contentChangedHere(local) : contentChangedThere(remote) else { return }
    try insertConflictCopy(of: remoteWins ? local : remote, keeping: remoteWins ? remote : local)
  }

  func insertConflictCopy(of loser: SyncRow, keeping winner: SyncRow) throws {
    let id = Self.conflictCopyID(of: winner.id, body: loser.text("body") ?? "")
    guard try db.first("SELECT 1 FROM cards WHERE id = ?", [id], { _ in true }) == nil else { return }
    let first = try db.first("SELECT MIN(sortKey) FROM cards WHERE projectID = ?", [winner.fields["projectID"] ?? .null]) { $0.textOrNil(0) } ?? nil
    let now = stamp
    var fields = loser.fields
    fields["id"] = .text(id)
    fields["projectID"] = winner.fields["projectID"] ?? .null
    fields["folderID"] = winner.fields["folderID"] ?? .null
    fields["conflictOf"] = .text(winner.id)
    fields["sortKey"] = .text(SortKey.before(first))
    fields["deletedAt"] = .null
    fields["isPinned"] = .int(0)
    for column in ["parentID", "todoAt", "startedAt", "completedAt", "piSessionID", "formerSessionIDs", "sessionBindingRevision"] { fields[column] = .null }
    fields["createdAt"] = now.sqlValue
    fields["modifiedAt"] = now.sqlValue
    fields["editedAt"] = .int(loser.edited)
    try overwrite(SyncRow(table: .cards, fields: fields))
  }

  private func removeFiles(of keys: [String]) throws -> [RemoteFailure] {
    guard !keys.isEmpty else { return [] }
    var failures: [RemoteFailure] = []
    _ = try reclaimFiles(candidates: { Set(keys) }) { key, error in
      failures.append(RemoteFailure(recordName: key, message: String(localized: "附件文件删除失败：\(String(describing: error))")))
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
