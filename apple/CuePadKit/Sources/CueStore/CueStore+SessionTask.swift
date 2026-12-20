import CueText
import Foundation

/// 任务是主体，会话是做它的那段对话：
/// - 活着的会话一定有任务（`ensureSessionTask`）；
/// - 一条会话同一时刻只属于一件顶层任务（`takeSession`）；
/// - 会话的标题跟着任务的名字（`pushTaskName`）。
extension CueStore {
  /// 会话还没有任务时，在它所在的项目里建一件空正文的顶层任务绑上它（名字回退到会话标题），交回建的那件。
  /// 写投送（对它说话、改它的设置）时经这里；宿主 Mac 写下活着的状态时也经这里（`sparingLaunch`），兜住旧版本与别的设备
  /// 没建任务就叫醒的、升级前就活着的——为某件任务开的（`createdForTaskID`）那件还没挂上卡时不建，它随那件任务收尾。
  @discardableResult
  func ensureSessionTask(_ sessionID: String, sparingLaunch: Bool = false) throws -> UUID? {
    guard let session = try sessionState(sessionID), !(sparingLaunch && session.createdForTaskID != nil) else { return nil }
    let held = try db.first(
      """
      SELECT 1 FROM cards c WHERE c.piSessionID = ?1 AND c.todoAt IS NOT NULL AND c.deletedAt IS NULL
        AND c.projectID IN (SELECT id FROM projects WHERE deletedAt IS NULL)
      UNION ALL SELECT 1 FROM deliveryRequests r WHERE r.targetRef = ?1 AND \(DeliveryRequest.endingSQL("r"))
      LIMIT 1
      """, [sessionID]) { _ in true } ?? false
    guard !held else { return nil }
    let task = try insertEmptyTask(in: session.projectID)
    try db.run("UPDATE cards SET piSessionID = ?1, startedAt = ?2, modifiedAt = ?2 WHERE id = ?3", [sessionID, stamp, task.id])
    return task.id
  }

  /// 两台设备各给同一条会话补了一件空任务时收成一件：手机写投送时建的那件与这句话分两次上传（投送走实时通道、卡走后台通道），
  /// 宿主 Mac 先收到这句话、叫醒会话时卡还没到，会自己再补一件。卡到了之后（`applyRemote`）按同一条规则收：
  /// 占着这条会话的没做完的顶层任务里有起了名或有子任务的，空的都删；全是空的，留 id 最小的那件。两边按同一份数据算出同一件，各删各的不打架。
  func collapseEmptyHolders(of sessionIDs: Set<String>) throws {
    for sessionID in sessionIDs.sorted() {
      let holders = try holders(of: sessionID)
      guard holders.count > 1 else { continue }
      let empty = try holders.filter(isEmptyTask)
      let dropped = empty.count == holders.count ? Array(empty.dropFirst()) : empty
      for task in dropped { _ = try purgeCards(where: "id = ?", [task.id]) }
    }
  }

  /// 空正文的顶层任务，排在项目最前；项目已不在时进默认项目。
  func insertEmptyTask(in project: UUID?) throws -> Card {
    let live = try project.flatMap { id in try db.first("SELECT 1 FROM projects WHERE id = ? AND deletedAt IS NULL", [id]) { _ in id } }
    let project = live ?? Project.defaultID
    return try insertCard("", project: project, parent: nil, todo: true, sortKey: SortKey.before(firstTopKey(in: project)))
  }

  /// 正占着这条会话、有名字（或有子任务）的那件没做完的顶层任务；会话空着、或占着它的是没起名的空任务时为 nil。
  public func taskHolding(_ sessionID: String, besides task: UUID? = nil) throws -> Card? {
    let target = try task.map(top(of:))
    for holder in try holders(of: sessionID) where holder.id != target {
      if try !isEmptyTask(holder) { return holder }
    }
    return nil
  }

  /// 交不了 `task` 的会话：正在做别的有名任务（`taskHolding`），挂上去必然被拒。
  public func sessionsTaken(besides task: UUID) throws -> Set<String> {
    let sessions = try db.query("SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND \(Self.taskOpen)") { $0.text(0) }
    return Set(try sessions.filter { try taskHolding($0, besides: task) != nil })
  }

  /// 会话要挂到 `task` 上之前：占着它的别的顶层任务是空的就并入（删掉那件空任务）；有名字的就拒绝，出路是先做完它或开新会话。
  func takeSession(_ sessionID: String, for task: UUID) throws {
    let target = try top(of: task)
    for holder in try holders(of: sessionID) where holder.id != target {
      guard try isEmptyTask(holder) else { throw CueStoreError.sessionTaken(TaskName(task: holder, session: nil).title) }
      _ = try purgeCards(where: "id = ?", [holder.id])
    }
  }

  /// 他撤回或划掉了开新会话的请求（`removeDeliveries`）：为它建的空任务没用上会话、也没别的投送指着它，就一起删掉。已在回收站的留着（还能撤销）。
  func discardUnusedEmptyTask(_ id: UUID) throws {
    guard let task = try find(Card.self, id), task.parentID == nil, task.deletedAt == nil, task.piSessionID == nil, task.formerSessionIDs.isEmpty, try isEmptyTask(task),
      try db.first("SELECT 1 FROM deliveryRequests WHERE cardID = ?", [id], { _ in true }) == nil else { return }
    _ = try purgeCards(where: "id = ?", [id])
  }

  private func holders(of sessionID: String) throws -> [Card] {
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID]) { $0.uuid(0) }
    return try Set(open.map(top(of:))).sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }.compactMap { try find(Card.self, $0) }
  }

  private func isEmptyTask(_ task: Card) throws -> Bool {
    guard CueSummary.plainTitle(of: task.body).isEmpty else { return false }
    return try db.first("SELECT 1 FROM cards WHERE parentID = ? AND todoAt IS NOT NULL AND deletedAt IS NULL", [task.id]) { _ in true } == nil
  }

  /// 把会话归属的那件事的名字推给会话当标题：一样（含在途的改名）就不推；事没起名、会话已休眠或正要休眠时不推（不为改名叫醒它）。
  func pushTaskName(to sessionID: String) throws {
    guard let session = try sessionState(sessionID), session.canEnd, try !sessionEnding(sessionID),
      let owner = try sessionOwners([sessionID])[sessionID] else { return }
    let title = CueSummary.plainTitle(of: owner.task.body)
    guard !title.isEmpty else { return }
    let name = CueName.clipped(title)
    let shown = session.title(renamedBy: try latestRenames(to: [sessionID])[sessionID], at: .always(at: timing.now()))
    guard name != shown else { return }
    _ = try insertDelivery(
      SessionConfig(name: name).stored, to: SendTarget(kind: .piSession, name: session.title, ref: sessionID), on: session.hostID, mode: .config, cue: false)
  }

  /// 任务（或其中一步）改了名字之后：把名字推给归属这件事的每个活着的会话。
  public func pushTaskNames(of task: UUID) throws {
    try write {
      let top = try top(of: task)
      let sessions = try db.query(
        "SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND id IN (\(Self.subtree(from: "SELECT ?")))", [top]) { $0.text(0) }
      let owners = try sessionOwners(sessions)
      for session in sessions where owners[session]?.task.id == top { try pushTaskName(to: session) }
    }
  }
}
