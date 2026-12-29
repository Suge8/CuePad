import CueText
import Foundation

extension CueStore {
  public func cards(in project: UUID) throws -> [Card] {
    try select(Card.self, where: "(\(Self.cardActive)) AND (\(Self.looseIdea)) AND projectID = ?", [project], orderBy: "sortKey, id")
  }

  public func trashedCards() throws -> [Card] {
    try select(Card.self, where: "deletedAt IS NOT NULL AND NOT \(Self.collectedEmptyTask("cards"))", orderBy: "deletedAt DESC, id")
  }

  /// 自动收进回收站的空任务：收的那一次写入里记下的（`Mark.collected`），只认这个记号，不在读的时候重推。没有可恢复的东西，回收站不列、
  /// "清空"不清（他不知道自己在清它，别的设备可能正给它起名），进回收站超过 `collectedEmptyLifetime` 由宿主清掉（`purgeCollectedEmptyTasks`）。
  /// 他自己删的（会话自己那件没写字的也是）照列、不到期清：界面上它用会话的标题当名字（`Card.name`），删了要能从回收站找回。
  static func collectedEmptyTask(_ alias: String) -> String {
    """
    EXISTS (SELECT 1 FROM marks m WHERE m.kind = '\(Mark.collectedKind)' AND m.subject = \(alias).id AND m.modifiedAt >= \(alias).deletedAt)
    """
  }

  public static let collectedEmptyLifetime: TimeInterval = 7 * 86_400

  public func card(_ id: UUID) throws -> Card? { try find(Card.self, id) }

  public func archived() throws -> [Card] {
    try select(
      Card.self,
      where: """
        (\(Self.cardVisible)) AND archivedAt IS NOT NULL
        AND (parentID IS NULL OR parentID NOT IN (SELECT id FROM cards WHERE archivedAt IS NOT NULL AND deletedAt IS NULL))
        """,
      orderBy: "archivedAt DESC, id")
  }

  public func handedSessions() throws -> [UUID: AgentHandoff] {
    let handOff = "r.cardID IS NOT NULL AND (r.mode = 'start' OR (r.targetRef IS NOT NULL AND r.mode IN (\(sqlList(DeliveryMode.toSession)))))"
      + " AND \(Self.latestHandoff("r")) AND \(Self.bindingCurrent("r"))"
    let rows = try db.query(
      """
      SELECT r.cardID, r.targetRef, NULL, 0 AS rank FROM deliveryRequests r WHERE \(handOff) AND r.mode != 'start' AND r.status IN (\(DeliveryStatus.openSQL))
      UNION ALL
      SELECT id, piSessionID, NULL, 1 FROM cards WHERE piSessionID IS NOT NULL AND deletedAt IS NULL
      UNION ALL
      SELECT r.cardID, r.targetRef, CASE WHEN r.mode = 'start' THEN r.content END, 2 FROM deliveryRequests r
      WHERE \(handOff) AND r.cardID NOT IN (SELECT id FROM cards WHERE piSessionID IS NOT NULL)
        AND (r.mode != 'start' OR r.status != '\(DeliveryStatus.failed.rawValue)')
      ORDER BY rank
      """
    ) { row in
      let launch = row.isNull(2) ? nil : LaunchRequest(stored: row.text(2))
      return (card: row.uuid(0), handoff: row.isNull(2) ? AgentHandoff.session(row.text(1)) : .launching(launch?.agent ?? .pi))
    }
    return Dictionary(rows.map { ($0.card, $0.handoff) }, uniquingKeysWith: { first, _ in first })
  }

  public func children(of parent: UUID) throws -> [Card] {
    try select(Card.self, where: "parentID = ? AND deletedAt IS NULL AND archivedAt IS NULL", [parent], orderBy: "sortKey, id")
  }

  public func tasks(_ statuses: TaskStatus...) throws -> [TaskGroup] {
    try taskGroups(Set(statuses))
  }

  public func tasks(in project: UUID, _ statuses: TaskStatus...) throws -> [Card] {
    try taskGroups(Set(statuses), project: project).flatMap(\.tasks)
  }

  private func taskGroups(_ wanted: Set<TaskStatus>, project: UUID? = nil) throws -> [TaskGroup] {
    let doneOnly = wanted == [.done]
    let tasks = try db.query(
      """
      SELECT \(Card.selection(as: "t")) FROM cards t LEFT JOIN projects p ON p.id = t.projectID
      WHERE \(Self.taskOnBoard("t")) \(doneOnly ? " AND t.completedAt IS NOT NULL" : "") \(project == nil ? "" : " AND t.projectID = ?")
      ORDER BY \(Self.taskProjectOrder), \(doneOnly ? Self.recentlyDone : "t.sortKey, t.id")
      """, project.map { [$0] } ?? []
    ) { Card(row: $0) }
    var groups: [TaskGroup] = []
    for task in tasks {
      if groups.last?.projectID == task.projectID, !groups.isEmpty {
        groups[groups.count - 1].tasks.append(task)
      } else {
        groups.append(TaskGroup(projectID: task.projectID, tasks: [task]))
      }
    }
    return groups.compactMap { group in
      let ordered = doneOnly ? group.tasks : Self.preorder(group.tasks).filter { $0.status.map(wanted.contains) ?? false }
      return ordered.isEmpty ? nil : TaskGroup(projectID: group.projectID, tasks: ordered)
    }
  }

  public func projectTasks(in project: UUID, doneLimit: Int) throws -> ProjectTasks {
    let open = "SELECT id FROM cards WHERE projectID = ?1 AND \(Self.taskOpen)"
    let trees = try db.query(
      """
      SELECT \(Card.selection(as: "t")) FROM cards t
      WHERE t.id IN (\(Self.subtree(from: "SELECT DISTINCT top FROM (\(Self.tops(of: open)))"))) AND \(Self.taskOnBoard("t"))
      ORDER BY t.sortKey, t.id
      """, [project]
    ) { Card(row: $0) }
    return ProjectTasks(
      trees: Self.preorder(trees),
      done: try tasksDone(in: project, limit: doneLimit),
      doneCount: try taskCounts(in: project).done,
      progress: try subtaskProgress(of: trees.filter { $0.completedAt == nil }.map(\.id)))
  }

  private static func preorder(_ tasks: [Card]) -> [Card] {
    let ids = Set(tasks.map(\.id))
    var children: [UUID: [Card]] = [:]
    for task in tasks { if let parent = task.parentID, ids.contains(parent) { children[parent, default: []].append(task) } }
    var ordered: [Card] = []
    func visit(_ task: Card) {
      ordered.append(task)
      for child in children[task.id] ?? [] { visit(child) }
    }
    for task in tasks where task.parentID.map({ !ids.contains($0) }) ?? true { visit(task) }
    return ordered
  }

  private static let taskWithParent =
    "FROM cards t LEFT JOIN cards u ON u.id = t.parentID AND \(taskOnBoard("u"))"
  private static let topLevel = "(u.id IS NULL OR (t.completedAt IS NULL AND u.completedAt IS NOT NULL))"

  public func taskCounts() throws -> [UUID: TaskCounts] { try taskCounts(scope: "", []) }

  public func taskCounts(in project: UUID) throws -> TaskCounts {
    try taskCounts(scope: "AND t.projectID = ?", [project])[project] ?? .zero
  }

  private func taskCounts(scope: String, _ arguments: [any SQLBindable]) throws -> [UUID: TaskCounts] {
    // GROUP BY 写成 +t.projectID：不然 SQLite 为省排序沿按项目的卡片索引逐张翻全部卡片，而不走 cards_todoAt 只翻任务
    let rows = try db.query(
      """
      SELECT t.projectID, SUM(t.completedAt IS NULL), SUM(t.completedAt IS NOT NULL)
      FROM (SELECT t.projectID, t.completedAt \(Self.taskWithParent)
      WHERE \(Self.taskOnBoard("t")) AND \(Self.topLevel) \(scope)) t
      GROUP BY +t.projectID
      """, arguments
    ) { (project: $0.uuid(0), counts: TaskCounts(open: Int($0.int(1)), done: Int($0.int(2)))) }
    return Dictionary(uniqueKeysWithValues: rows.map { ($0.project, $0.counts) })
  }

  public func tasksDone(since: Date? = nil, in project: UUID? = nil, limit: Int? = nil) throws -> [Card] {
    var scope = "", arguments: [any SQLBindable] = []
    if let since {
      scope += " AND t.completedAt >= ?"
      arguments.append(since)
    }
    if let project {
      scope += " AND t.projectID = ?"
      arguments.append(project)
    }
    return try db.query(
      """
      SELECT \(Card.selection(as: "t")) \(Self.taskWithParent)
      WHERE \(Self.taskOnBoard("t")) AND t.completedAt IS NOT NULL AND \(Self.topLevel)\(scope)
      ORDER BY \(Self.recentlyDone) LIMIT ?
      """, arguments + [limit ?? -1]
    ) { Card(row: $0) }
  }

  /// 做完的顶层任务按天分：每一件是哪个项目、哪一刻做完的（数每天几件用，不解正文；收进归档的照样算在做完那天），
  /// 与今天零点起做完的、置顶的整张（次序同 `tasksDone`）。更早做完的整张另读（`tasksDoneEarlier`）。
  /// 今天有做完的时，读它的订阅在下一个零点被叫醒重读：今天做完的挪进更早做完的由读取自己定，不靠界面盯着日子；今天没有就没有要挪的。
  public func tasksDoneByDay() throws -> DoneByDay {
    let today = Calendar.current.startOfDay(for: timing.now())
    let all = try db.query(
      """
      SELECT t.id, t.projectID, t.completedAt FROM cards t LEFT JOIN cards u ON u.id = t.parentID AND \(Self.taskKept("u"))
      WHERE \(Self.taskKept("t")) AND t.completedAt IS NOT NULL AND u.id IS NULL
      """
    ) { (id: $0.uuid(0), project: $0.uuid(1), at: $0.date(2)) }
    if all.contains(where: { $0.at >= today }) { expire(after: today) }
    let recent = try db.query(
      """
      SELECT \(Card.selection(as: "t")) \(Self.taskWithParent)
      WHERE \(Self.topDone) AND (t.completedAt >= ?1 OR t.isPinned)
      ORDER BY \(Self.recentlyDone)
      """, [today]
    ) { Card(row: $0) }
    return DoneByDay(today: today, all: all, recent: recent)
  }

  /// 今天以前做完的整张读出（`project` 为 nil 是全部项目），最近的 `limit` 件，次序同 `tasksDone`：往下翻到时才读，过了零点重读。
  public func tasksDoneEarlier(in project: UUID?, limit: Int = -1) throws -> [Card] {
    let today = Calendar.current.startOfDay(for: timing.now())
    expire(after: today)
    var arguments: [any SQLBindable] = [today, limit]
    if let project { arguments.append(project) }
    return try db.query(
      """
      SELECT \(Card.selection(as: "t")) \(Self.taskWithParent)
      WHERE \(Self.topDone) AND \(Self.doneEarlier) \(project == nil ? "" : "AND t.projectID = ?3")
      ORDER BY \(Self.recentlyDone) LIMIT ?2
      """, arguments
    ) { Card(row: $0) }
  }

  private static let topDone = "\(taskOnBoard("t")) AND t.completedAt IS NOT NULL AND \(topLevel)"
  private static let doneEarlier = "t.completedAt < ?1 AND NOT t.isPinned"

  private func expire(after today: Date) { expire(at: Calendar.current.date(byAdding: .day, value: 1, to: today)!) }

  public func subtaskProgress() throws -> [UUID: TaskProgress] { try subtaskProgress(scope: "", []) }

  public func subtaskProgress(of parents: some Sequence<UUID>) throws -> [UUID: TaskProgress] {
    try subtaskProgress(scope: "AND parentID IN (SELECT value FROM json_each(?))", [Self.idList(parents)])
  }

  private func subtaskProgress(scope: String, _ arguments: [any SQLBindable]) throws -> [UUID: TaskProgress] {
    try Self.subtaskProgress(scope: scope, arguments, in: db)
  }

  static func subtaskProgress(scope: String, _ arguments: [any SQLBindable], in db: SQLite) throws -> [UUID: TaskProgress] {
    let rows = try db.query(
      """
      SELECT parentID, COUNT(*), COUNT(completedAt),
        CAST(AVG(CASE WHEN completedAt > startedAt THEN completedAt - startedAt END) AS INTEGER) FROM cards
      WHERE parentID IS NOT NULL AND \(taskOnBoard()) \(scope)
      GROUP BY parentID
      """, arguments
    ) { (parent: $0.uuid(0), progress: TaskProgress(done: Int($0.int(2)), total: Int($0.int(1)), stepTime: $0.intOrNil(3).map { Double($0) / 1000 })) }
    return Dictionary(uniqueKeysWithValues: rows.map { ($0.parent, $0.progress) })
  }
}

public struct DoneByDay: Sendable {
  /// 今天零点：分开的那一刻
  public let today: Date
  /// 做完的每一件，收进归档的也在
  public let all: [(id: UUID, project: UUID, at: Date)]
  /// 今天做完的与置顶的，不含收进归档的
  public let recent: [Card]
}
