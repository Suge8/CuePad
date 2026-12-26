import CueText
import Foundation

extension Schema {
  static let defaultProject = """
    INSERT INTO projects (id, name, icon, color, isPinned, deletedAt, createdAt, modifiedAt, intro)
    VALUES ('\(Project.defaultID.uuidString.lowercased())', '\(Project.defaultName)', 'house', '#8A8A84', 0, NULL, 0, 0, NULL)
    ON CONFLICT(id) DO NOTHING;
    """

  /// 记录类型声明了列的表（`Table.fields`）由声明生成，其余本机表写在这里。
  static let create = """
    \(Table.allCases.filter { !$0.fields.isEmpty }.map(\.create).joined(separator: "\n"))

    CREATE INDEX cards_projectID_sortKey ON cards(projectID, sortKey);
    CREATE INDEX cards_parentID ON cards(parentID);
    CREATE INDEX cards_deletedAt ON cards(deletedAt) WHERE deletedAt IS NOT NULL;
    CREATE INDEX cards_todoAt ON cards(todoAt) WHERE todoAt IS NOT NULL;
    CREATE INDEX cards_piSessionID ON cards(piSessionID) WHERE piSessionID IS NOT NULL;
    CREATE INDEX cards_formerSessionIDs ON cards(id) WHERE formerSessionIDs IS NOT NULL;
    CREATE INDEX sendRecords_sentAt ON sendRecords(sentAt);
    CREATE INDEX sendRecords_cardID_sentAt ON sendRecords(cardID, sentAt);
    CREATE INDEX sendRecords_deliveryID ON sendRecords(deliveryID) WHERE deliveryID IS NOT NULL;
    CREATE INDEX attachments_hash ON attachments(hash);
    CREATE INDEX piSessionStates_hostID ON piSessionStates(hostID);
    \(taskOriginIndex)
    \(calledByIndex)
    CREATE INDEX piSessionStates_sessionID ON piSessionStates(sessionID);
    \(stateIndex)
    \(launchTokenIndex)
    \(hostedIndex)
    CREATE INDEX piSessionStates_projectID ON piSessionStates(projectID, stateSince);
    \(progressIndexes)
    -- 指向带模型的目录记录的只有在线会话，进程没了的只指向只有命令的那几份：回收没人用的目录时不必翻全部历史
    CREATE INDEX piSessionStates_catalogID ON piSessionStates(catalogID) WHERE catalogID IS NOT NULL;
    \(folderIndex)
    CREATE INDEX previews_sessionID_createdAt ON previews(sessionID, createdAt);
    CREATE INDEX piMessages_sessionID_seq ON piMessages(sessionID, seq);
    \(transcriptAgeIndex)
    CREATE INDEX deliveryRequests_status ON deliveryRequests(status, createdAt);
    CREATE INDEX piSessions_cwd ON piSessions(cwd);
    \(agentIndex)
    CREATE INDEX cueMessages_createdAt ON cueMessages(createdAt);
    \(toDeliverIndex)
    CREATE INDEX cueLines_order ON cueLines(createdAt, id);
    CREATE INDEX cueLines_remindAt ON cueLines(remindAt) WHERE remindAt IS NOT NULL;
    CREATE INDEX marks_kind ON marks(kind, subject, modifiedAt);
    CREATE INDEX agentLibraryFiles_host ON agentLibraryFiles(hostID);

    -- 承载会话的进程：pid 与启动时刻（微秒），只在本机（SessionProcess）。
    CREATE TABLE piProcesses (sessionID TEXT PRIMARY KEY NOT NULL, pid INTEGER NOT NULL, startedAt INTEGER NOT NULL) STRICT;

    -- 项目绑定的代码目录：路径因设备而异，只在本机。Pi 会话按 cwd 归入项目时用它。
    CREATE TABLE projectDirectories (
      projectID TEXT PRIMARY KEY NOT NULL, directory TEXT NOT NULL
    ) STRICT;

    \(taskReadings)

    \(syncRecordsTable)
    -- 同步的本机状态：同步区令牌（zoneToken）与上次同步的 iCloud 账号（account）。
    CREATE TABLE syncState (key TEXT PRIMARY KEY NOT NULL, value BLOB NOT NULL) STRICT;

    -- Cue 记忆的摘要缓存。lineIDs：生成摘要时有序输入的完整指纹；事实或行序变了，摘要随之作废
    CREATE TABLE cueSummaries (
      lo INTEGER NOT NULL, hi INTEGER NOT NULL, text TEXT NOT NULL, lineIDs TEXT NOT NULL, createdAt INTEGER NOT NULL, PRIMARY KEY (lo, hi)
    ) STRICT;

    \(writeSeq)
    \(openedStepsCleared)
    \(transcriptBroken)

    -- trigram 分词：中文等无空格文本可子串匹配；LIKE 在其上对任意长度关键字都正确（3 字符以上走索引）。
    CREATE VIRTUAL TABLE searchIndex USING fts5(text, refID, kind UNINDEXED, tokenize = 'trigram');
    \(searchTriggers(table: "projects", column: "name", kind: "project"))
    \(searchTriggers(table: "cards", column: "body", kind: "card"))
    \(pendingIndexes(Table.synced))
    \(defaultProject)
    """
}
