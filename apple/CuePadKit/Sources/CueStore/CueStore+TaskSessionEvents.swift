import Foundation

extension CueStore {
  /// 卡与投送的变化、会话读到的新一轮（有了新回复就是在用）、事离开会话与他对会话说话的记号（`Mark.sessionLeft`、`Mark.spokenTo`：
  /// 去向读它们，同步来的卡可能不带原来挂着的会话）
  /// 记下牵涉的任务（`task`）与会话（`session`），写完时由宿主对这些会话重新判（`settleSession`）；
  /// 挂着会话的卡被永久删除记 `purged`（`endPurgedSessions`），有没有内容都算：宿主补的空任务所在的项目被清除，会话也不该换一件接着活。
  /// 不是他删的空任务（`collectedEmptyTask`）被清除不算：到期清、别的 Mac 清了同步来、旧版手机清空回收站，都不是他要结束会话。
  /// 不设主键靠 `INSERT OR IGNORE` 去重：外层语句是 upsert（同步写入）时，触发器里的 OR IGNORE 让位给外层的冲突处理，重复就报错。
  static let taskSessionEvents = """
    CREATE TEMP TABLE taskSessionEvents (task TEXT, session TEXT, purged INTEGER);
    CREATE TEMP TRIGGER taskSessionCardInserted AFTER INSERT ON main.cards
    WHEN NEW.todoAt IS NOT NULL
    BEGIN INSERT INTO taskSessionEvents VALUES (NEW.id, NEW.piSessionID, NULL); END;
    CREATE TEMP TRIGGER taskSessionCardChanged AFTER UPDATE OF completedAt, archivedAt, deletedAt, parentID, projectID, sortKey, piSessionID ON main.cards
    WHEN NEW.todoAt IS NOT NULL AND (OLD.completedAt IS NOT NEW.completedAt OR OLD.archivedAt IS NOT NEW.archivedAt OR OLD.deletedAt IS NOT NEW.deletedAt
      OR OLD.parentID IS NOT NEW.parentID OR OLD.projectID IS NOT NEW.projectID OR OLD.sortKey IS NOT NEW.sortKey OR OLD.piSessionID IS NOT NEW.piSessionID)
    BEGIN
      INSERT INTO taskSessionEvents VALUES (NEW.id, NEW.piSessionID, NULL);
      INSERT INTO taskSessionEvents VALUES (OLD.parentID, OLD.piSessionID, NULL);
    END;
    CREATE TEMP TRIGGER taskSessionCardRemoved AFTER DELETE ON main.cards
    WHEN OLD.todoAt IS NOT NULL
    BEGIN INSERT INTO taskSessionEvents VALUES (
      OLD.parentID, OLD.piSessionID, OLD.piSessionID IS NOT NULL AND NOT \(collectedEmptyTask("OLD")));
    END;
    CREATE TEMP TRIGGER taskSessionProjectInserted AFTER INSERT ON main.projects
    WHEN NEW.deletedAt IS NOT NULL
    BEGIN INSERT INTO taskSessionEvents SELECT id, piSessionID, NULL FROM cards WHERE projectID = NEW.id AND todoAt IS NOT NULL; END;
    CREATE TEMP TRIGGER taskSessionProjectChanged AFTER UPDATE OF deletedAt ON main.projects
    WHEN OLD.deletedAt IS NOT NEW.deletedAt
    BEGIN INSERT INTO taskSessionEvents SELECT id, piSessionID, NULL FROM cards WHERE projectID = NEW.id AND todoAt IS NOT NULL; END;
    CREATE TEMP TRIGGER taskSessionSourceInserted AFTER INSERT ON main.piSessionStates
    WHEN NEW.createdForTaskID IS NOT NULL
    BEGIN INSERT INTO taskSessionEvents VALUES (NEW.createdForTaskID, NEW.sessionID, NULL); END;
    CREATE TEMP TRIGGER taskSessionSourceChanged AFTER UPDATE OF createdForTaskID, hosted, agent ON main.piSessionStates
    WHEN NEW.createdForTaskID IS NOT NULL AND (
      OLD.createdForTaskID IS NOT NEW.createdForTaskID OR OLD.hosted IS NOT NEW.hosted OR OLD.agent IS NOT NEW.agent)
    BEGIN INSERT INTO taskSessionEvents VALUES (NEW.createdForTaskID, NEW.sessionID, NULL); END;
    CREATE TEMP TRIGGER sessionRecapChanged AFTER UPDATE OF lastPrompt, lastReply, pendingPrompt, answeredAt ON main.piSessionStates
    WHEN OLD.lastPrompt IS NOT NEW.lastPrompt OR OLD.lastReply IS NOT NEW.lastReply OR OLD.pendingPrompt IS NOT NEW.pendingPrompt
      OR OLD.answeredAt IS NOT NEW.answeredAt
    BEGIN INSERT INTO taskSessionEvents VALUES (NULL, NEW.sessionID, NULL); END;
    CREATE TEMP TRIGGER sessionLeftMarked AFTER INSERT ON main.marks
    WHEN NEW.kind IN (\(sessionLeftKinds))
    BEGIN INSERT INTO taskSessionEvents VALUES (NULL, NEW.subject, NULL); END;
    CREATE TEMP TRIGGER sessionLeftRemarked AFTER UPDATE OF modifiedAt ON main.marks
    WHEN NEW.kind IN (\(sessionLeftKinds)) AND OLD.modifiedAt IS NOT NEW.modifiedAt
    BEGIN INSERT INTO taskSessionEvents VALUES (NULL, NEW.subject, NULL); END;
    CREATE TEMP TRIGGER sessionRequestInserted AFTER INSERT ON main.deliveryRequests
    WHEN NEW.mode IN (\(sessionModes))
    BEGIN INSERT INTO taskSessionEvents VALUES (CASE WHEN NEW.mode = 'start' THEN NEW.cardID END, NEW.targetRef, NULL); END;
    CREATE TEMP TRIGGER sessionRequestSettled AFTER UPDATE OF status, mode, targetRef ON main.deliveryRequests
    WHEN OLD.mode IN (\(sessionModes)) AND OLD.status IN (\(DeliveryStatus.openSQL))
      AND (NEW.status NOT IN (\(DeliveryStatus.openSQL)) OR NEW.mode IS NOT OLD.mode OR OLD.targetRef IS NOT NEW.targetRef)
    BEGIN INSERT INTO taskSessionEvents VALUES (CASE WHEN OLD.mode = 'start' THEN OLD.cardID END, OLD.targetRef, NULL); END;
    CREATE TEMP TRIGGER sessionRequestRemoved AFTER DELETE ON main.deliveryRequests
    WHEN OLD.mode IN (\(sessionModes)) AND OLD.status IN (\(DeliveryStatus.openSQL))
    BEGIN INSERT INTO taskSessionEvents VALUES (CASE WHEN OLD.mode = 'start' THEN OLD.cardID END, OLD.targetRef, NULL); END;
    """

  private static let sessionLeftKinds = "'\(Mark.sessionLeft(own: true))', '\(Mark.sessionLeft(own: false))', '\(Mark.spokenToKind)'"

  /// 送进会话的（话、命令、改设置）与开新会话的请求：在路上与了结都牵动会话要不要休眠。
  private static let sessionModes = sqlList(DeliveryMode.requiresReadySession.union([.start]).sorted { $0.rawValue < $1.rawValue })

  /// 写完时：不是宿主的只清掉记下的变化；宿主对牵涉的每条会话判一次。判的时候又写了（请休眠、作罢）记下的新变化接着判，直到没有。
  func reconcileTaskSessionEvents() throws {
    while true {
      let events = try db.query("SELECT DISTINCT task, session, purged FROM taskSessionEvents") {
        (task: $0.uuidOrNil(0), session: $0.textOrNil(1), purged: $0.intOrNil(2) == 1)
      }
      guard !events.isEmpty else { return }
      try db.run("DELETE FROM taskSessionEvents")
      guard host != nil else { return }
      try endPurgedSessions(Set(events.filter(\.purged).compactMap(\.session)))
      var touched = Set(events.compactMap(\.session))
      for task in Set(events.compactMap(\.task)) { touched.formUnion(try sessions(of: task)) }
      for session in touched.sorted() { try settleSession(session) }
    }
  }

  /// 挂着它的任务被他永久删除（清空回收站、在回收站里删、项目被清除，或别的设备这样做了同步来）、手上再没有没做完的事的活会话：
  /// 宿主当场点名结束（会停下正在跑的一轮）。永久删除是他明确不要了；放进回收站时仍等它干完这一轮（规则 A）。
  /// 手上还有别的没做完的事的不结束。自动删的空任务走回收站（`dropEmptyTask`），到期清掉时不算他删的（触发器排除带记号的），不到这里。
  private func endPurgedSessions(_ sessions: Set<String>) throws {
    for id in sessions.sorted() {
      guard let session = try sessionState(id), session.hostID == host, session.canEnd,
        try db.first("SELECT 1 FROM cards WHERE piSessionID = ? AND \(Self.taskOpen)", [id], { _ in true }) == nil else { continue }
      _ = try requestControl(
        .end, of: SendTarget(kind: .piSession, name: session.title, ref: id), on: session.hostID, cue: false,
        content: DeliveryRequest.EndKind.explicit.stored)
    }
  }

  /// 这件事（顶层任务连同子任务）牵涉的会话：绑着的与为它开的。
  private func sessions(of task: UUID) throws -> [String] {
    let top = try top(of: task)
    return try db.query(
      """
      SELECT piSessionID FROM cards WHERE piSessionID IS NOT NULL AND (id = ?1 OR id IN (\(Self.subtree(from: "SELECT ?2"))))
      UNION SELECT sessionID FROM piSessionStates WHERE createdForTaskID IN (\(Self.subtree(from: "SELECT ?2", includingDeleted: true)))
      """, [task, top]) { $0.text(0) }
  }
}
