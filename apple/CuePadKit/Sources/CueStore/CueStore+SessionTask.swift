import CueText
import Foundation

/// 任务是主体，会话是做它的那段对话：
/// - 活着的会话一定有任务，叫来帮忙的跟着叫它的那条（`SessionState.calledBy`），其余的（`fillTask`，由宿主补；挂过任务、手上只剩关掉了的事的随任务休眠）；要叫醒一条没有任务的会话的那台自己建：
///   开新会话（`requestLaunch`）、对手上没有可重开的事的会话说话（`taskForWaking`），都在同一次写入里；
/// - 一条会话同一时刻只属于一件顶层任务（`requireSessionFree`；挂上有名的之后，多出来的由宿主收，`tidyTasks`）；
/// - 会话的标题跟着任务的名字（`titling`，只由宿主在接上进程、一轮开始、一轮停下时对齐）。
extension CueStore {
  /// 在会话所在的项目里补一件空正文的顶层任务、挂上它（名字回退到会话标题），交回这件的编号。
  /// 为它开会话的那件任务还没同步到（`awaitsLaunchCard`）不补，那件到了就挂上。待办与开始的时间：
  /// - 宿主为要补任务的会话（`need` 判 `.fill`）补（`at` 为 nil）：不算进展，取会话自己最近一轮的时间（没有就取它开出来的时间），
  ///   且不晚于项目现在的进展（`projectProgress`），项目先后不动；
  /// - 说话的那台建的（`taskForWaking`）：这句话的时间。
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

  /// 对一条手上没有可重开的事的会话说一句不带卡的话：从没挂过任务，或最近那件是解绑、交走、删、归档离开的（他这句话之后它自成一件事，
  /// `departure` 为 nil 或 `.unbound`；Cue 说的不让交走、删、归档过的会话自成一件事）。这句话会叫醒或用上它，宿主不在、或这句话没送到时，
  /// 没人给它补任务，看板与侧栏上都看不到。与开新会话同一种情形：说话的那台在同一次写入里建那件空任务、挂这条会话（`fillTask`），
  /// 这句话带着它：没送到时它就是这句话的落点，撤回、划掉时它没用上就一起删（`discardUnusedEmptyTask`）。两台各建了一件的，宿主留一件
  /// 收一件（`tidyTasks`）；说话的那台数据旧、没建的，宿主按同一个去向补（`need` 的 `.fill`）。可重开的只有最近完成、仍挂着它的那件（规则 B）。
  func taskForWaking(_ sessionID: String, at moment: Date) throws -> UUID? {
    guard let session = try sessionState(sessionID), session.calledBy == nil, try holders(of: sessionID).isEmpty else { return nil }
    switch try departure(of: session) {
    case nil, .unbound?: return try fillTask(of: session, at: moment)
    case .done?, .away?: return nil
    }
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
  /// 判空任务（`emptyTask`）、回收站列表读它。跨设备合并时只看这件自己的（`keepingContent`）：下面的一步是单独的记录，父任务删了就提到上层。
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
  // INDEXED BY：emptyTask 里的 parentID IS NULL 在 SQLite 看来是等值条件，不指定就沿 cards_parentID 翻全部顶层卡（5000 张卡约 2 ms，
  // taskOnBoard 每次读取要算好几遍），挂会话的卡只有几张
  // 是视图、不是拼进语句的一段：这段定义自己套了五层子查询，原样嵌进 `taskOnBoard`，读任务的语句再套上几层就超出 iOS 26 上
  // SQLite 的解析栈（`SQLite.init`；项目页取任务那条要 107 层）。视图的定义单独解析，不算进用它的语句。
  // 是临时视图：定义跟着代码走，各连接开库时自己建（`CueStore.init`），不进库的结构、不用迁移。要在迁移之后建：改列名时 SQLite 把所有视图
  // 重新核对一遍，视图指着的表或列那时还没有，迁移就失败。
  static let shadowedEmptyTasks = """
    CREATE TEMP VIEW shadowedEmptyTasks AS
    SELECT e.id FROM cards e INDEXED BY cards_piSessionID WHERE e.piSessionID IS NOT NULL AND e.todoAt IS NOT NULL AND e.completedAt IS NULL AND e.deletedAt IS NULL
      AND e.archivedAt IS NULL AND \(emptyTask("e")) AND NOT \(sessionOwnsItself("e.piSessionID"))
    """

  /// 不是被盖住的空任务。先看这一行自己能不能是（挂着会话、顶层、自己没字没钉）：不能的不必算那一组，SQLite 到第一次用到才算
  /// `shadowedEmptyTasks`，读一条会话、一件有名的事时多半用不上它。
  static func notShadowed(_ alias: String?) -> String {
    let c = alias.map { "\($0)." } ?? ""
    return "(\(c)piSessionID IS NULL OR \(c)parentID IS NOT NULL OR \(ownContent(body: "\(c)body", pinned: "\(c)isPinned")) OR \(c)id NOT IN (SELECT id FROM shadowedEmptyTasks))"
  }

  /// 这条会话自成一件事，挂着它的空任务就是它那件事：不是叫来帮忙的（`SessionState.calledBy`，跟着叫它的那条；不认得这一栏的旧版会替它建），
  /// 没有有名的事（空任务之外的，含步骤）挂着它没做完，最近离开它的有名的事
  /// （`latestDeparture`，不算空任务）没有、或是被解绑（含交走、删、归档之后他又对它说过话）。
  /// 不是时，它名下的空任务被盖住（`shadowedEmptyTasks`，宿主收），收掉的也不算离开它的那件（`departure`）；
  /// 自成一件事之后补的、说话时建的那件不会被更早离开的有名任务盖住，补了不会再收。
  static func sessionOwnsItself(_ session: String) -> String {
    """
    (NOT EXISTS (
      SELECT 1 FROM cards n WHERE n.piSessionID = \(session) AND n.todoAt IS NOT NULL AND NOT \(emptyTask("n"))
        AND n.completedAt IS NULL AND n.deletedAt IS NULL AND n.archivedAt IS NULL
        AND n.projectID NOT IN (SELECT id FROM projects WHERE deletedAt IS NOT NULL))
      AND NOT EXISTS (SELECT 1 FROM piSessionStates h WHERE h.sessionID = \(session) AND h.calledBy IS NOT NULL)
      AND COALESCE((SELECT kind FROM (\(latestDeparture(session, createdFor: "(SELECT createdForTaskID FROM piSessionStates WHERE sessionID = \(session))", empties: "0")))), 'unbound') = 'unbound')
    """
  }

  /// 宿主让一条会话同一时刻只挂一件没做完的顶层任务（规则 3），按它手上的数据收（会话活着、结束了都收）：
  /// - 被盖住的空任务（`shadowedEmptyTasks`：有名的那件还挂着，做没做完都算；或交给了别的会话）收进回收站；
  /// - 还挂着几件有名的（内容赢之后救回来的那件仍挂着会话；数据没同步的设备并入、带卡说话，宿主照挂不再判占用）：留下归属的那一件
  ///   （与读取处 `sessionOwners` 挑的同一件），其余解绑，卡还在、只是不再挂这条会话；
  /// - 还挂着几件空的（只来自旧数据）：留归属的那件，其余收走。
  func tidyTasks(of sessionID: String) throws {
    let shadowed = try db.query("SELECT id FROM shadowedEmptyTasks WHERE id IN (SELECT id FROM cards WHERE piSessionID = ?)", [sessionID]) {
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
  /// 同一次写入里记下它是自动收的（`Mark.collected`）：回收站不列它、"清空"不清它、七天后由宿主清（`collectedEmptyTask`）。
  /// 只有没挂会话、从没上传过的直接清除（别处没有它）。挂着会话的从没上传过也走回收站：清除挂着会话的卡算他永久删除，宿主当场点名结束
  /// 那条会话（`endPurgedSessions`），清除也不留它离开会话的记录（`departure`）。
  private func dropEmptyTask(_ id: UUID) throws {
    guard let task = try find(Card.self, id), task.deletedAt == nil else { return }
    if task.piSessionID == nil, try db.first("SELECT 1 FROM syncRecords WHERE recordName = ?", [id], { _ in true }) == nil {
      _ = try purgeCards(where: "id = ?", [id])
    } else {
      let now = stamp
      _ = try trashRow(task, at: now)
      try putMark(.collected(id), at: now)
    }
  }

  /// 交不了 `task` 的会话：正在做别的有名任务（`taskHolding`）的、叫来帮忙的，挂上去必然被拒（`requireSessionFree`）。
  public func sessionsTaken(besides task: UUID) throws -> Set<String> {
    let sessions = try db.query("SELECT DISTINCT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND \(Self.taskOpen)") { $0.text(0) }
    let helpers = try db.query("SELECT sessionID FROM piSessionStates WHERE calledBy IS NOT NULL") { $0.text(0) }
    return Set(try sessions.filter { try taskHolding($0, besides: task) != nil } + helpers)
  }

  /// 会话要挂到 `task` 上之前：占着它的是别的有名任务就拒绝，出路是先做完它或开新会话；占着的是空任务就照挂，那件由宿主收（`tidyTasks`）。
  /// 叫来帮忙的（`calledBy`）归叫它的那条，不挂任务。
  func requireSessionFree(_ sessionID: String, for task: UUID) throws {
    if let session = try sessionState(sessionID), session.calledBy != nil { throw CueStoreError.sessionTaken(try shownName(of: session)) }
    if let holder = try taskHolding(sessionID, besides: task) { throw CueStoreError.sessionTaken(TaskName(task: holder, session: nil).title) }
  }

  /// 他撤回或划掉了为一件空任务发的请求（`removeDeliveries`）：那件没用上、也没别的投送指着它，就一起删掉。已在回收站的留着（还能撤销）。
  /// 没用上：开新会话的（`waking` 为 nil）没挂上会话；说话时建的（`taskForWaking`，`waking` 是那条会话）挂着的会话此后状态没变过（没醒、没开工）。
  /// 他自己带的空卡说话不删：送到之前它还没挂这条会话。删掉的那件不是他删的（`Mark.collected`）；挂着会话的，这件事离开了它，
  /// 同一次写入里记一次"交走"（`Mark.sessionLeft`），去向按它算。
  func discardUnusedEmptyTask(_ id: UUID, waking session: String? = nil) throws {
    guard let task = try find(Card.self, id), task.deletedAt == nil, task.formerSessionIDs.isEmpty, try isEmptyTask(task),
      try db.first("SELECT 1 FROM deliveryRequests WHERE cardID = ?", [id], { _ in true }) == nil else { return }
    if let session {
      guard task.piSessionID == session, let state = try sessionState(session), state.stateSince <= task.createdAt else { return }
    } else {
      guard task.piSessionID == nil else { return }
    }
    try dropEmptyTask(id)
    if let session { try putMark(.sessionLeft(session, own: false), at: stamp) }
  }

  private func holders(of sessionID: String) throws -> [Card] {
    let open = try db.query("SELECT id FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [sessionID]) { $0.uuid(0) }
    return try Set(open.map(top(of:))).sorted { $0.uuidString.lowercased() < $1.uuidString.lowercased() }.compactMap { try find(Card.self, $0) }
  }

  private func isEmptyTask(_ task: Card) throws -> Bool {
    try db.first("SELECT 1 FROM cards c WHERE c.id = ? AND \(Self.emptyTask("c"))", [task.id]) { _ in true } ?? false
  }
}
