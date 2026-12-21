import CueText
import Foundation

/// 任务是主体，会话是做它的那段对话：
/// - 在用的会话一定有任务（`fillTask`，只由宿主补）；
/// - 一条会话同一时刻只属于一件顶层任务（`requireSessionFree`；挂上有名的之后，它那件空的由宿主收，`dropShadowedEmptyTasks`）；
/// - 会话的标题跟着任务的名字（`alignTitle`，只由宿主对齐）。
extension CueStore {
  /// 宿主为在用（`inUse`）、手上却没有自己的任务（`ownsTask`）的会话在它所在的项目里补一件空正文的顶层任务（名字回退到会话标题）：
  /// 从没挂过的，与挂过的都交走、解除了的。只有关掉了的事（做完、删了、归档）的不补，它按 `need` 收；
  /// 为它开会话的那件任务还没同步到（`awaitsLaunchCard`）也不补，那件到了就挂上。
  /// 补的那件不算进展：待办与开始的时间取会话自己最近一轮的时间（项目先后已经算过它），不把项目往前挪。
  func fillTask(of session: SessionState) throws {
    guard try !ownsTask(session), try inUse(session), try !awaitsLaunchCard(session) else { return }
    let task = try insertEmptyTask(in: session.projectID)
    let round = [session.turnStartedAt, session.answeredAt].compactMap(\.self).max() ?? session.createdAt
    try db.run(
      "UPDATE cards SET piSessionID = ?1, todoAt = ?2, startedAt = ?2, modifiedAt = ?3 WHERE id = ?4", [session.sessionID, round, stamp, task.id])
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

  /// "空任务"只有这一个定义：没做完、正文去掉空白后为空（只有一张图不算空）、没有任何子卡（含回收站里的、灵感）、没置顶、没有 Cue 定时的顶层任务。
  static func emptyTask(_ alias: String) -> String {
    """
    (\(alias).parentID IS NULL AND \(alias).isPinned = 0 AND TRIM(\(alias).body, char(32, 9, 10, 13)) = ''
      AND NOT EXISTS (SELECT 1 FROM cards k WHERE k.parentID = \(alias).id)
      AND NOT EXISTS (SELECT 1 FROM cueLines WHERE taskID = \(alias).id AND \(scheduled)))
    """
  }

  /// 被同一条会话上一件有名的没做完任务盖住的空任务（`emptyTask`）：宿主还没收（`dropShadowedEmptyTasks`）、宿主不在线时，
  /// 各台都只认有名的那件，空的不出卡、不计数、不算归属（`taskOnBoard`）。
  static let shadowedEmptyTasks = """
    SELECT e.id FROM cards e WHERE e.piSessionID IS NOT NULL AND e.todoAt IS NOT NULL AND e.completedAt IS NULL AND e.deletedAt IS NULL
      AND e.archivedAt IS NULL AND \(emptyTask("e")) AND EXISTS (
        SELECT 1 FROM cards n WHERE n.piSessionID = e.piSessionID AND n.id <> e.id AND n.todoAt IS NOT NULL AND n.completedAt IS NULL
          AND n.deletedAt IS NULL AND n.archivedAt IS NULL AND NOT \(emptyTask("n")))
    """

  /// 宿主收掉被有名任务盖住的空任务（`shadowedEmptyTasks`）。
  func dropShadowedEmptyTasks(of sessionID: String) throws {
    let shadowed = try db.query("SELECT id FROM (\(Self.shadowedEmptyTasks)) WHERE id IN (SELECT id FROM cards WHERE piSessionID = ?)", [sessionID]) {
      $0.uuid(0)
    }
    for id in shadowed { try dropEmptyTask(id) }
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

  /// 会话要挂到 `task` 上之前：占着它的是别的有名任务就拒绝，出路是先做完它或开新会话；占着的是空任务就照挂，那件由宿主收（`dropShadowedEmptyTasks`）。
  func requireSessionFree(_ sessionID: String, for task: UUID) throws {
    if let holder = try taskHolding(sessionID, besides: task) { throw CueStoreError.sessionTaken(TaskName(task: holder, session: nil).title) }
  }

  /// 他撤回或划掉了开新会话的请求（`removeDeliveries`）：为它建的空任务没用上会话、也没别的投送指着它，就一起删掉。已在回收站的留着（还能撤销）。
  func discardUnusedEmptyTask(_ id: UUID) throws {
    guard let task = try find(Card.self, id), task.deletedAt == nil, task.piSessionID == nil, task.formerSessionIDs.isEmpty, try isEmptyTask(task),
      try db.first("SELECT 1 FROM deliveryRequests WHERE cardID = ?", [id], { _ in true }) == nil else { return }
    try dropEmptyTask(id)
  }

  private func holders(of sessionID: String) throws -> [Card] {
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID]) { $0.uuid(0) }
    return try Set(open.map(top(of:))).sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }.compactMap { try find(Card.self, $0) }
  }

  private func isEmptyTask(_ task: Card) throws -> Bool {
    try db.first("SELECT 1 FROM cards c WHERE c.id = ? AND \(Self.emptyTask("c"))", [task.id]) { _ in true } ?? false
  }

  /// 宿主把会话的标题对齐到它那件事的名字：接上或恢复进程时、事改了名字时（含同步来的，`settleSession`）。
  /// 只在进程接着时改（`attached`，不为改名把闲置退出的拉起来）、这家能改名（`AgentCapabilities.rename`）、事有名字、
  /// 和会话现在的标题不一样、也还没为这个名字请过（改名或开会话时带的名字；请过没改成的不反复请）。
  func alignTitle(of session: SessionState) throws {
    guard session.capabilities.contains(.rename), try attached(session),
      let owner = try sessionOwners([session.sessionID])[session.sessionID] else { return }
    let title = CueSummary.plainTitle(of: owner.task.body)
    guard !title.isEmpty else { return }
    let name = CueName.clipped(title)
    guard name != session.title, try latestRenames(to: [session.sessionID])[session.sessionID]?.config?.name != name,
      try launchName(of: session) != name else { return }
    _ = try insertDelivery(
      SessionConfig(name: name).stored, to: SendTarget(kind: .piSession, name: session.title, ref: session.sessionID), on: session.hostID,
      mode: .config, cue: false)
  }

  private func launchName(of session: SessionState) throws -> String? {
    guard let token = session.launchToken else { return nil }
    return try select(DeliveryRequest.self, where: "mode = '\(DeliveryMode.start.rawValue)' AND \(Self.launchToken("deliveryRequests")) = ?", [token])
      .first?.launch?.name
  }

  /// 进程接着：托管的会话闲置退出后记录仍是活着的（`StateRecorder.exited`），进程在不在看本机的 piProcesses；没托管的活着就是进程在。
  private func attached(_ session: SessionState) throws -> Bool {
    guard session.hosted else { return true }
    return try db.first("SELECT 1 FROM piProcesses WHERE sessionID = ?", [session.sessionID]) { _ in true } ?? false
  }
}
