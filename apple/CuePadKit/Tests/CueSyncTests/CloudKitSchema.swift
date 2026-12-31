import CueStore
import Foundation

@testable import CueSync

/// CloudKit 数据结构（cktool 的 .ckdb 文本），由记录映射推出，不手写第二份。
/// 只生成部署产物，App 不用：提交的文件是 `apple/CloudKit/cuepad.ckdb`，`CloudKitSchemaTests` 比对它、按需重新生成。
///
/// 生产环境的结构只能增不能删，开发环境导入的结构也不能删掉生产里已有的字段与类型：已下线的（`retired`）照原样声明，
/// 客户端不再读写它们。
///
/// 每一类的 `___recordID` 都带索引，CloudKit 才许按类型查：升级后新加的表靠它补拉（`ZonePuller.fillPage`）。
enum CloudKitSchema {
  static let retiredFields: [String: [(name: String, declaration: String)]] = [
    "sessionViewers": [("sessionID", "STRING")],
    "cards": [("cueFollows", "INT64"), ("isFavorite", "INT64"), ("numbering", "STRING"), ("seenAt", "INT64"), ("shelvedUntil", "INT64")],
    "projects": [("goalCardID", "STRING"), ("sortKey", "STRING")],
    "sendRecords": [("taskID", "STRING"), ("partIDs", "STRING")],
    "deliveryRequests": [("taskID", "STRING"), ("partIDs", "STRING"), ("resultDetail", "ENCRYPTED STRING")],
    "piMessages": [("toolCount", "INT64")],
    "cueMessages": [
      ("acceptance", "INT64"), ("choices", "ENCRYPTED STRING"), ("answer", "ENCRYPTED STRING"), ("answeredAt", "INT64"), ("ask", "STRING"),
      ("askAction", "ENCRYPTED STRING"), ("askRule", "ENCRYPTED STRING"), ("setAsideBy", "STRING"),
    ],
    "cueState": [("woke", "STRING")],
    "directoryBindings": [("hostName", "ENCRYPTED STRING")],
    "piSessionStates": [("models", "ENCRYPTED STRING"), ("commands", "ENCRYPTED STRING"), ("failure", "STRING")],
    "cueProfile": [("allows", "ENCRYPTED STRING")],
  ]
  /// 有哪些、按什么次序写，看 `RecordMapper.retired`：少声明一个，生成的就与提交的对不上
  static let retiredTypes: [String: [(name: String, declaration: String)]] = [
    "cueRead": [("modifiedAt", "INT64")],
    "tags": [("color", "STRING"), ("createdAt", "INT64"), ("modifiedAt", "INT64"), ("name", "ENCRYPTED STRING")],
    "cardTags": [("cardID", "STRING"), ("createdAt", "INT64"), ("modifiedAt", "INT64"), ("tagID", "STRING")],
    "probes": [
      ("kind", "STRING"), ("modifiedAt", "INT64"), ("origin", "STRING"), ("peerAppliedAt", "INT64"),
      ("peerFetchStartedAt", "INT64"), ("run", "STRING"), ("sentAt", "INT64"), ("seq", "INT64"),
    ],
    "tasks": [
      ("content", "ENCRYPTED STRING"), ("projectID", "STRING"), ("sortKey", "STRING"), ("startedAt", "INT64"),
      ("completedAt", "INT64"), ("piSessionID", "STRING"), ("createdAt", "INT64"), ("modifiedAt", "INT64"), ("parentID", "STRING"),
    ],
  ]

  static func generate() async throws -> String {
    let directory = FileManager.default.temporaryDirectory.appending(path: "cuepad-schema-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try CueStore(location: .isolated(directory))

    var types: [String] = []
    for table in Table.synced {
      let columns = try RawDB(URL(filePath: store.databasePath)).rows("SELECT name, type FROM pragma_table_info('\(table.rawValue)')")
      let sqlTypes = Dictionary(uniqueKeysWithValues: columns.map { ($0[0], $0[1]) })
      var fields: [(name: String, declaration: String)] = [("\"___recordID\"", "REFERENCE QUERYABLE")]
      for field in table.syncedFields where field.name != "id" {
        let queryable = AlertSubscriptions.queriedColumns[table]?.contains(field.name) == true
        let type = ["INTEGER": "INT64", "BLOB": "BYTES"][sqlTypes[field.name]] ?? "STRING"
        fields.append((field.name, [field.storage == .encrypted ? "ENCRYPTED" : nil, type, queryable ? "QUERYABLE" : nil].compactMap { $0 }.joined(separator: " ")))
      }
      if table == .attachments { fields.append((RecordMapper.fileKey, "ASSET")) }
      fields += retiredFields[table.rawValue] ?? []
      types.append(recordType(table.rawValue, fields))
    }
    types.append(recordType(PeerFloor.recordType, [("\"___recordID\"", "REFERENCE QUERYABLE"), (PeerFloor.field, "INT64")]))
    types.append(recordType(RelaySecret.recordType, [("\"___recordID\"", "REFERENCE QUERYABLE"), (RelaySecret.field, "ENCRYPTED BYTES")]))
    // 实时活动取证并进了诊断区（deviceDiagnostics）；生产结构删不掉，留着这一型
    types.append(recordType("activityDiagnostics", [("\"___recordID\"", "REFERENCE QUERYABLE"), ("report", "ENCRYPTED BYTES")]))
    types.append(recordType(
      DiagnosticZone.recordType,
      [("\"___recordID\"", "REFERENCE QUERYABLE"), (DiagnosticZone.contentField, "ENCRYPTED BYTES"), (DiagnosticZone.nameField, "ENCRYPTED STRING")]))
    for retired in RecordMapper.retired {
      types.append(recordType(retired, [("\"___recordID\"", "REFERENCE QUERYABLE")] + retiredTypes[retired]!))
    }
    return "DEFINE SCHEMA\n\n" + types.joined(separator: "\n\n") + "\n"
  }

  private static func recordType(_ name: String, _ fields: [(name: String, declaration: String)]) -> String {
    let width = fields.map(\.name.count).max() ?? 0
    var lines = fields.map { "        \($0.name.padding(toLength: width, withPad: " ", startingAt: 0)) \($0.declaration)," }
    lines.append(#"        GRANT WRITE TO "_creator","#)
    lines.append(#"        GRANT CREATE TO "_icloud""#)
    return "    RECORD TYPE \(name) (\n" + lines.joined(separator: "\n") + "\n    );"
  }
}
