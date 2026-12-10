public enum Table: String, Codable, Sendable, CaseIterable {
  case projects, cards, sendRecords, attachments, piSessions, projectDirectories
  case piSessionStates, agentCatalogs, deliveryRequests, directoryBindings, piMessages, previews, accountQuotas
  case cueMessages, cueLines, cueProfile, cueState, marks, cueSummaries, macPresence, macAgents, sessionViewers, agentLibraries, agentLibraryFiles
  case activityDestinations
  case writeCounter
  case syncRecords
}

extension Table {
  package static let synced: [Table] = [
    .projects, .cards, .sendRecords, .attachments, .piSessionStates, .agentCatalogs, .deliveryRequests, .directoryBindings, .piMessages,
    .previews, .accountQuotas,
    .cueMessages, .cueLines, .cueProfile, .cueState, .marks, .macPresence, .macAgents, .sessionViewers, .agentLibraries,
    .agentLibraryFiles, .activityDestinations,
  ]

  package static let live: [Table: Urgency] = [
    .deliveryRequests: .when("t.status != 'executing'"),
    .piSessionStates: .when("t.notify IS NOT NULL"),
    .cueState: .gathered,
    .cueMessages: .always, .cueLines: .always, .cueProfile: .always, .macPresence: .always, .sessionViewers: .always,
    .activityDestinations: .always, .macAgents: .always, .agentLibraries: .always, .agentLibraryFiles: .always,
  ]

  package enum Urgency: Sendable {
    case always
    case when(String)
    case gathered
  }

  package static let notifyFlagged: Set<Table> = [.piSessionStates, .cueMessages]

  /// 同步表进 CKRecord 的列（同步行 `SyncRow` 的键）。
  package var columns: [String] { syncedFields.map(\.name) }

  package var syncedFields: [Field] { fields.filter { $0.storage != .local } }

  /// 由记录类型声明列的表（`Record.columns`）；其余本机表的建表语句写在 `Schema.create`。
  var fields: [Field] {
    switch self {
    case .projects: Project.columns.fields
    case .cards: Card.columns.fields
    case .sendRecords: SendRecord.columns.fields
    case .attachments: Attachment.columns.fields
    case .piSessions: IndexedSession.columns.fields
    case .piSessionStates: SessionState.columns.fields
    case .agentCatalogs: AgentCatalog.columns.fields
    case .deliveryRequests: DeliveryRequest.columns.fields
    case .directoryBindings: DirectoryBinding.columns.fields
    case .piMessages: ChatMessage.columns.fields
    case .previews: PreviewItem.columns.fields
    case .accountQuotas: AccountQuota.columns.fields
    case .cueMessages: CueMessage.columns.fields
    case .cueLines: CueMemoryLine.columns.fields
    case .cueProfile: CueProfile.columns.fields
    case .cueState: CueState.columns.fields
    case .marks: Mark.columns.fields
    case .macPresence: MacPresence.columns.fields
    case .macAgents: MacAgents.columns.fields
    case .agentLibraries: AgentLibrary.columns.fields
    case .agentLibraryFiles: LibraryFileText.columns.fields
    case .sessionViewers: Viewer.columns.fields
    case .activityDestinations: ActivityDestination.columns.fields
    case .projectDirectories, .cueSummaries, .writeCounter, .syncRecords: []
    }
  }

  var create: String {
    let columns = fields
    return "CREATE TABLE \(rawValue) (\n  \(columns.map { "\($0.name) \($0.definition)" }.joined(separator: ",\n  "))\n) STRICT;"
  }
}

/// 表的一列，不带记录类型（`RecordColumn` 去掉键路径）：同步表的进 CKRecord 的明文字段（结构性的：排序键、时间、引用、标志）、
/// 加密字段（用户内容，服务器看不见、不能查询），或只留本机。
/// 记录上带的列声明时没有默认的去向：加列时必须选，选错的内容以明文进 iCloud，生产环境改不回来。
package struct Field: Sendable {
  package enum Storage: Sendable { case plain, encrypted, local }
  package let name: String
  package let storage: Storage
  let definition: String
}

protocol Record: Sendable {
  static var table: Table { get }
  static var columns: RecordColumns<Self> { get }
  static var selection: String { get }
  init(row: RecordRow<Self>)
}

extension Record {
  static var selection: String { columns.names.joined(separator: ", ") }

  init(row: Row) { self.init(row: RecordRow(row)) }

  var bindings: [SQLValue] { Self.columns.values(of: self) }
}
