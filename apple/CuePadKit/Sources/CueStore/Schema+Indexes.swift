import CueText

extension Schema {
  static func pendingIndexes(_ tables: [Table]) -> String {
    """
    \(syncRecordsIndexes)
    \(tables.map(modifiedIndex).joined(separator: "\n"))
    """
  }

  static let cardProgressIndex = "CREATE INDEX cards_projectID_progress ON cards(projectID, \(CueStore.cardProgress));"
  static let progressIndexes = """
    \(cardProgressIndex)
    CREATE INDEX piSessionStates_projectID_turn ON piSessionStates(projectID, \(CueStore.turnProgress));
    """

  static func modifiedIndex(_ table: Table) -> String {
    "CREATE INDEX \(table.rawValue)_modified ON \(table.rawValue)(id, modifiedAt);"
  }
  static let folderIndex = """
    CREATE INDEX piSessionStates_folder ON piSessionStates(hostID, folder, stateSince, sessionID, projectID)
      WHERE \(CueStore.hasFolder);
    """
  static let transcriptAgeIndex = "CREATE INDEX piMessages_sessionID_at ON piMessages(sessionID, at, createdAt);"
  static let taskOriginIndex = "CREATE INDEX piSessionStates_createdForTaskID ON piSessionStates(createdForTaskID) WHERE createdForTaskID IS NOT NULL;"
  static let calledByIndex = "CREATE INDEX piSessionStates_calledBy ON piSessionStates(calledBy) WHERE calledBy IS NOT NULL;"
  static let agentIndex = "CREATE INDEX piSessions_agent ON piSessions(agent);"
  static let toDeliverIndex = "CREATE INDEX cueMessages_toDeliver ON cueMessages(createdAt) WHERE \(CueStore.toDeliver);"
  static let unheardIndex = "CREATE INDEX cueMessages_unheard ON cueMessages(createdAt) WHERE \(CueStore.unheard);"
  static let reportsIndex = "CREATE INDEX cueMessages_reports ON cueMessages(taskID) WHERE \(CueStore.reports);"
  static let stateIndex = "CREATE INDEX piSessionStates_state ON piSessionStates(state, stateSince, projectID, id);"
  static let launchTokenIndex = "CREATE INDEX piSessionStates_launchToken ON piSessionStates(launchToken) WHERE launchToken IS NOT NULL;"
  static let hostedIndex = "CREATE INDEX piSessionStates_hosted ON piSessionStates(hostID, sessionID) WHERE \(CueStore.hostedOrLaunched);"

  static let writeSeq = """
    CREATE TABLE writeCounter (seq INTEGER NOT NULL) STRICT;
    INSERT INTO writeCounter (seq) VALUES (0);
    \(stamped("piSessionStates", when: sessionChanges))
    \(stamped("cards", when: ["completedAt", "parentID", "todoAt"]))
    \(stamped("deliveryRequests", when: ["status"]))
    \(cueMessageWrites)
    \(markWrites)
    """

  static let markWrites = stamped("marks", when: ["modifiedAt"])

  /// Mac 本机记的这一轮点开过的详情（`openedSteps`）只有这一轮落成回答时用得上：会话结束、被打断收尾、换到另一台 Mac 之后
  /// 这台不再读到它的新记录，那一栏也就没人清。不论哪条路径（本机收尾、同步来的别台那一版）改了状态或所在的 Mac，都经过这里；
  /// 写这一栏时也看一次：已结束的会话上，没落成回答的那一轮照样摆着、照样能点开。
  static let openedStepsCleared = """
    CREATE TRIGGER piSessionStates_openedSteps_cleared AFTER UPDATE OF state, hostID, openedSteps ON piSessionStates
      WHEN new.openedSteps IS NOT NULL AND (new.state IN (\(sqlList(WorkState.closed))) OR new.hostID IS NOT old.hostID)
      BEGIN UPDATE piSessionStates SET openedSteps = NULL WHERE rowid = new.rowid; END;
    """

  /// 库里的对话少了一句，就不再是整段：接着往后写会缺一截（`CueStore.upsertSessions`）。清理、别的 Mac 清理后同步来的删除（一段会分几批到）、
  /// 清空这台设备，都经过这里。在跑的各拍收进回答时删掉（`CueStore.landing`），对话没有少。
  static let transcriptBroken = """
    CREATE TRIGGER piSessions_transcribed_broken AFTER DELETE ON piMessages WHEN old.role != '\(ChatRole.beat.rawValue)'
      BEGIN UPDATE piSessions SET transcribed = NULL WHERE id = old.sessionID AND transcribed IS NOT NULL; END;
    """

  /// 同一份内容的最后一条附件记录删了，小图跟着删：本机清理、别处同步来的删除、清空这台设备，都经过这里。
  static let thumbsFollowAttachments = """
    CREATE TRIGGER attachments_thumbs AFTER DELETE ON attachments WHEN NOT EXISTS (SELECT 1 FROM attachments WHERE hash = old.hash)
      BEGIN DELETE FROM thumbs WHERE id = old.hash; END;
    """

  private static let cueMessageWrites = """
    \(stamped("cueMessages", when: ["answeredRequests"]))
    CREATE INDEX cueMessages_writeSeq ON cueMessages(writeSeq);
    """

  private static func stamped(_ table: String, when columns: [String]) -> String {
    """
      CREATE TRIGGER \(table)_writeSeq_insert AFTER INSERT ON \(table) BEGIN \(stamp(table)) END;
      CREATE TRIGGER \(table)_writeSeq_update AFTER UPDATE OF \(columns.joined(separator: ", ")) ON \(table) WHEN \(changed(columns)) BEGIN \(stamp(table)) END;
      """
  }

  static let sessionChanges = ["state", "stateSince", "answeredAt", "bootID"]

  private static func changed(_ columns: [String]) -> String { columns.map { "old.\($0) IS NOT new.\($0)" }.joined(separator: " OR ") }

  private static func stamp(_ table: String) -> String {
    "UPDATE writeCounter SET seq = seq + 1; UPDATE \(table) SET writeSeq = (SELECT seq FROM writeCounter) WHERE rowid = new.rowid;"
  }

  static func searchTriggers(table: String, column: String, kind: String) -> String {
    let remove = #"DELETE FROM searchIndex WHERE searchIndex MATCH 'refID: "' || old.id || '"';"#
    let add = """
      INSERT INTO searchIndex(text, refID, kind)
      SELECT new.\(column), new.id, '\(kind)' WHERE new.\(column) <> '';
      """
    return """
      CREATE TRIGGER searchIndex_\(table)_insert AFTER INSERT ON \(table) BEGIN \(add) END;
      CREATE TRIGGER searchIndex_\(table)_update AFTER UPDATE OF \(column) ON \(table) BEGIN \(remove) \(add) END;
      CREATE TRIGGER searchIndex_\(table)_delete AFTER DELETE ON \(table) BEGIN \(remove) END;
      """
  }
}
