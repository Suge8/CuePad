import CueText
import Foundation

/// 任务是主体，会话是做它的那段对话：
/// - 活着的会话一定有任务（`fillTask`，由宿主补；挂过任务、手上只剩关掉了的事的随任务休眠）；要叫醒一条没有任务的会话的那台自己建：
///   开新会话（`requestLaunch`）、对没有任务的已结束会话说话（`taskForWaking`），都在同一次写入里；
/// - 一条会话同一时刻只属于一件顶层任务（`requireSessionFree`；挂上有名的之后，多出来的由宿主收，`tidyTasks`）；
/// - 会话的标题跟着任务的名字（`titling`，只由宿主在接上进程、一轮开始、一轮停下时对齐）。
extension CueStore {
  /// 在会话所在的项目里补一件空正文的顶层任务、挂上它（名字回退到会话标题），交回这件的编号。
  /// 为它开会话的那件任务还没同步到（`awaitsLaunchCard`）不补，那件到了就挂上。待办与开始的时间：
  /// - 宿主为要补任务的会话（`need` 判 `.fill`）补（`at` 为 nil）：不算进展，取会话自己最近一轮的时间（没有就取它开出来的时间），
  ///   且不晚于项目现在的进展（`projectProgress`），项目先后不动；
  /// - 对没有任务的已结束会话说话时（`taskForWaking`）：这句话的时间。
  @discardableResult
  func fillTask(of session: SessionState, at moment: Date? = nil) throws -> UUID? {
    guard try !awaitsLaunchCard(session) else { return nil }
    let project = try liveProject(session.projectID)
    var time = moment
    if time == nil {
      let round = [session.turnStartedAt, session.answeredAt].compactMap(\.self).max() ?? session.createdAt
      let progress = try db.first("SELECT \(Self.projectProgress("projects")) FROM projects WHERE id = ?", [project]) { $0.date(0) } ?? round
      time = min(round, progress)
    }
    let task = try insertEmptyTask(in: project)
    try db.run("UPDATE cards SET piSessionID = ?1, todoAt = ?2, startedAt = ?2, modifiedAt = ?3 WHERE id = ?4", [session.sessionID, time, stamp, task.id])
    return task.id
  }

  /// 对一条没有任务的已结束会话说话（不带卡）：这句话会叫醒它，宿主不在、或这句话没送到时，没人给它补任务，看板与侧栏上都看不到。
  /// 与开新会话同一种情形，说话的那台在同一次写入里建那件空任务、挂这条会话（`fillTask`），这句话带着它：没送到时它就是这句话的落点，
  /// 撤回、划掉时它没用上就一起删（`discardUnusedEmptyTask`）。两台各建了一件的，宿主留一件收一件（`tidyTasks`）。
  /// 没有任务：没有任务挂过它、也不是为哪件开的（回收站里的空任务不算，看不见）。有过的按规则 B 重开最近那件，不建。
  func taskForWaking(_ sessionID: String, at moment: Date) throws -> UUID? {
    guard let session = try sessionState(sessionID), session.state == .known(.ended), try db.first(
      """
      SELECT 1 FROM cards c WHERE (\(Self.usedSession("c", "?1")) OR c.id = ?2) AND c.todoAt IS NOT NULL
        AND NOT (c.deletedAt IS NOT NULL AND \(Self.emptyTask("c")))
      """, [sessionID, session.createdForTaskID], { _ in true }) == nil else { return nil }
    return try fillTask(of: session, at: moment)
  }

  /// 开出这条会话的请求带着一件任务，那张卡还没到这台：卡与请求分两条通道同步，到了由 `claimLaunchedCards` 挂上。
  private func awaitsLaunchCard(_ session: SessionState) throws -> Bool {
    guard let token = session.launchToken else { return false }
    return try db.first(
      """
      SELECT 1 FROM deliveryRequests r WHERE r.mode = '\(DeliveryMode.start.rawValue)' AND \(Self.launchToken("r")) = ?
        AND r.status != '\(DeliveryStatus.failed.rawValue)' AND r.cardID IS NOT NULL AND NOT EXISTS (SELECT 1 FROM cards c WHERE c.id = r.cardID)
      """, [token]) { _ in true } ?? false
  }

  /// 空正文的顶层任务，排在项目最前；项目已不在时进默认项目。
  func insertEmptyTask(in project: UUID?) throws -> Card {
    let project = try liveProject(project)
    return try insertCard("", project: project, parent: nil, todo: true, sortKey: SortKey.before(firstTopKey(in: project)))
  }

  private func liveProject(_ project: UUID?) throws -> UUID {
    try project.flatMap { id in try db.first("SELECT 1 FROM projects WHERE id = ? AND deletedAt IS NULL", [id]) { _ in id } } ?? Project.defaultID
  }

  /// 正占着这条会话、有名字（或有子任务）的那件没做完的顶层任务；会话空着、或占着它的是没起名的空任务时为 nil。
  public func taskHolding(_ sessionID: String, besides task: UUID? = nil) throws -> Card? {
    let target = try task.map(top(of:))
    for holder in try holders(of: sessionID) where holder.id != target {
      if try !isEmptyTask(holder) { return holder }
    }
    return nil
  }

  /// 一张卡"有内容"只有这一个定义：它自己的（`ownContent`：正文去掉空白后不空，只有一张图也算；置顶），
  /// 或挂在它上面的（`attachedContent`：任何子卡，含回收站里的、灵感；有效的 Cue 定时）。
  /// 判空任务（`emptyTask`）、合并时有内容的一边赢（`keepingContent`）、救回删掉的空父任务（`restoreEmptiedParents`）、回收站列表都读它。
  /// 参数是 SQL 表达式：表里的列，或合并时绑定的另一版的值。
  static func hasContent(id: String, body: String, pinned: String) -> String {
    "(\(ownContent(body: body, pinned: pinned)) OR \(attachedContent(id: id)))"
  }

  static func ownContent(body: String, pinned: String) -> String {
    "(TRIM(COALESCE(\(body), ''), char(32, 9, 10, 13)) <> '' OR COALESCE(\(pinned), 0) = 1)"
  }

  static func attachedContent(id: String) -> String {
    """
    (EXISTS (SELECT 1 FROM cards k WHERE k.parentID = \(id)) OR EXISTS (SELECT 1 FROM cueLines WHERE taskID = \(id) AND \(scheduled)))
    """
  }

  /// 空任务：没有内容（`hasContent`）的顶层任务。
  static func emptyTask(_ alias: String) -> String {
    "(\(alias).parentID IS NULL AND NOT \(hasContent(id: "\(alias).id", body: "\(alias).body", pinned: "\(alias).isPinned")))"
  }

  /// 被盖住的空任务（`emptyTask`）：挂着的会话不是自成一件事（`sessionOwnsItself`），它的事是那件有名的。宿主还没收（`tidyTasks`）、
  /// 宿主不在线时，各台都只认有名的那件，空的不出卡、不计数、不算归属（`taskOnBoard`）。
  static let shadowedEmptyTasks = """
    SELECT e.id FROM cards e WHERE e.piSessionID IS NOT NULL AND e.todoAt IS NOT NULL AND e.completedAt IS NULL AND e.deletedAt IS NULL
      AND e.archivedAt IS NULL AND \(emptyTask("e")) AND NOT \(sessionOwnsItself("e.piSessionID"))
    """

  /// 这条会话自成一件事，挂着它的空任务就是它那件事：没有有名的事（空任务之外的，含步骤）挂着它没做完，自它最近一次被解绑
  /// （`Mark.sessionLeft` own）以来也没有有名的事离开它（挂着它做完、删掉、归档，或交给了别的会话）。
  /// 不是时，它名下的空任务被盖住（`shadowedEmptyTasks`，宿主收），收掉的也不算离开它的那件（`departure`）；
  /// 解绑之后补的那件（`fillTask`）不会被更早离开的有名任务盖住，补了不会再收。
  static func sessionOwnsItself(_ session: String) -> String {
    let unbound = "(SELECT modifiedAt FROM marks WHERE kind = '\(Mark.sessionLeft(own: true))' AND subject = \(session))"
    return """
      (NOT EXISTS (
        SELECT 1 FROM cards n WHERE n.piSessionID = \(session) AND n.todoAt IS NOT NULL AND NOT \(emptyTask("n"))
          AND ((n.completedAt IS NULL AND n.deletedAt IS NULL AND n.archivedAt IS NULL) OR \(unbound) IS NULL
            OR MAX(COALESCE(n.completedAt, 0), COALESCE(n.archivedAt, 0), COALESCE(n.deletedAt, 0)) > \(unbound)))
        AND NOT EXISTS (
          SELECT 1 FROM marks h WHERE h.kind = '\(Mark.sessionLeft(own: false))' AND h.subject = \(session)
            AND (\(unbound) IS NULL OR h.modifiedAt > \(unbound))))
      """
  }

  /// 宿主让一条会话同一时刻只挂一件没做完的顶层任务（规则 3），按它手上的数据收（会话活着、结束了都收）：
  /// - 被盖住的空任务（`shadowedEmptyTasks`：有名的那件还挂着，做没做完都算；或交给了别的会话）收进回收站；
  /// - 还挂着几件有名的（内容赢之后救回来的那件仍挂着会话；数据没同步的设备并入、带卡说话，宿主照挂不再判占用）：留下归属的那一件
  ///   （与读取处 `sessionOwners` 挑的同一件），其余解绑，卡还在、只是不再挂这条会话；
  /// - 还挂着几件空的（只来自旧数据）：留归属的那件，其余收走。
  func tidyTasks(of sessionID: String) throws {
    let shadowed = try db.query("SELECT id FROM (\(Self.shadowedEmptyTasks)) WHERE id IN (SELECT id FROM cards WHERE piSessionID = ?)", [sessionID]) {
      $0.uuid(0)
    }
    for id in shadowed { try dropEmptyTask(id) }
    let holders = try holders(of: sessionID)
    guard holders.count > 1, let kept = try sessionOwners([sessionID])[sessionID]?.task.id else { return }
    for holder in holders where holder.id != kept {
      if try isEmptyTask(holder) {
        try dropEmptyTask(holder.id)
      } else {
        try releaseSession(sessionID, from: holder.id)
      }
    }
  }

  /// `task`（连同子任务）不再挂这条会话：会话记进用过的（`formerSessionIDs`），绑定换一版，压过别处旧的绑定。
  private func releaseSession(_ sessionID: String, from task: UUID) throws {
    let leaves = try db.query("SELECT id FROM cards WHERE piSessionID = ?1 AND id IN (\(Self.subtree(from: "SELECT ?2")))", [sessionID, task]) { $0.uuid(0) }
    for leaf in leaves {
      _ = try reviseSessionBinding(leaf, explicit: true)
      try db.run("UPDATE cards SET \(Self.keepingFormerSession("NULL")), piSessionID = NULL, modifiedAt = ? WHERE id = ?", [stamp, leaf])
    }
  }

  /// 自动删空任务一律走回收站（`trashRow`），不清除：别的设备可能正给它起名、加步骤，合并时有内容的一边赢（`keepingContent`）。
  /// 只有从没上传过的直接清除（别处没有它）。回收站列表不列空任务（`trashedCards`）。
  private func dropEmptyTask(_ id: UUID) throws {
    guard let task = try find(Card.self, id), task.deletedAt == nil else { return }
    if try db.first("SELECT 1 FROM syncRecords WHERE recordName = ?", [id], { _ in true }) == nil {
      _ = try purgeCards(where: "id = ?", [id])
    } else {
      _ = try trashRow(task, at: stamp)
    }
  }

  /// 交不了 `task` 的会话：正在做别的有名任务（`taskHolding`），挂上去必然被拒。
  public func sessionsTaken(besides task: UUID) throws -> Set<String> {
    let sessions = try db.query("SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND \(Self.taskOpen)") { $0.text(0) }
    return Set(try sessions.filter { try taskHolding($0, besides: task) != nil })
  }

  /// 会话要挂到 `task` 上之前：占着它的是别的有名任务就拒绝，出路是先做完它或开新会话；占着的是空任务就照挂，那件由宿主收（`tidyTasks`）。
  func requireSessionFree(_ sessionID: String, for task: UUID) throws {
    if let holder = try taskHolding(sessionID, besides: task) { throw CueStoreError.sessionTaken(TaskName(task: holder, session: nil).title) }
  }

  /// 他撤回或划掉了为一件空任务发的请求（`removeDeliveries`）：那件没用上、也没别的投送指着它，就一起删掉。已在回收站的留着（还能撤销）。
  /// 没用上：开新会话的（`waking` 为 nil）没挂上会话；对已结束会话说话的（`taskForWaking`，`waking` 是那条会话）挂着的会话此后没再醒过。
  /// 他自己带的空卡说话不删：送到之前它还没挂这条会话。
  func discardUnusedEmptyTask(_ id: UUID, waking session: String? = nil) throws {
    guard let task = try find(Card.self, id), task.deletedAt == nil, task.formerSessionIDs.isEmpty, try isEmptyTask(task),
      try db.first("SELECT 1 FROM deliveryRequests WHERE cardID = ?", [id], { _ in true }) == nil else { return }
    if let session {
      guard task.piSessionID == session, let state = try sessionState(session), state.state == .known(.ended), state.stateSince <= task.createdAt
      else { return }
    } else {
      guard task.piSessionID == nil else { return }
    }
    try dropEmptyTask(id)
  }

  private func holders(of sessionID: String) throws -> [Card] {
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID]) { $0.uuid(0) }
    return try Set(open.map(top(of:))).sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }.compactMap { try find(Card.self, $0) }
  }

  private func isEmptyTask(_ task: Card) throws -> Bool {
    try db.first("SELECT 1 FROM cards c WHERE c.id = ? AND \(Self.emptyTask("c"))", [task.id]) { _ in true } ?? false
  }
}
