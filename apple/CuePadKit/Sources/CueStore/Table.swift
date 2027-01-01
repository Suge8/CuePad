public enum Table: String, Codable, Sendable, CaseIterable {
  case projects, cards, sendRecords, attachments, piSessions, projectDirectories
  case piSessionStates, agentCatalogs, deliveryRequests, directoryBindings, piMessages, previews, accountQuotas
  case cueMessages, cueLines, cueProfile, cueState, marks, macPresence, macAgents, sessionViewers, agentLibraries, agentLibraryFiles
  case activityDestinations
  case thumbs
  case folderCopies, tokenDays
  case writeCounter
  case syncRecords
}

extension Table {
  /// iCloud 一条记录连字段不超过 1 MB（文件不算），留出名字与加密的余量。
  public static let recordLimit = 900_000

  package static let synced: [Table] = [
    .projects, .cards, .sendRecords, .attachments, .piSessionStates, .agentCatalogs, .deliveryRequests, .directoryBindings, .piMessages,
    .previews, .accountQuotas,
    .cueMessages, .cueLines, .cueProfile, .cueState, .marks, .macPresence, .macAgents, .sessionViewers, .agentLibraries,
    .agentLibraryFiles, .activityDestinations, .thumbs, .folderCopies, .tokenDays,
  ]

  package static let live: [Table: Urgency] = [
    .deliveryRequests: .when("t.status != 'executing'"),
    .piSessionStates: .when("t.notify IS NOT NULL"),
    .cueState: .gathered,
    // 会话停下的那一版走这条通道：叫停的标记不能比它晚到，否则别的 Mac 上的 Cue 先看到停下、认不出是他叫的
    .marks: .when("t.kind = '\(Mark.stoppedKind)'"),
    .cueMessages: .always, .cueLines: .always, .cueProfile: .always, .macPresence: .always, .sessionViewers: .always,
    .activityDestinations: .always, .macAgents: .always, .agentLibraries: .always, .agentLibraryFiles: .always, .folderCopies: .always,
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

  /// 声明了列的记录类型（`Record.columns`）；其余本机表的建表语句写在 `Schema.create`，marks 的列声明在 `Mark` 上、读写不经记录类型。
  var record: (any Record.Type)? {
    switch self {
    case .projects: Project.self
    case .cards: Card.self
    case .sendRecords: SendRecord.self
    case .attachments: Attachment.self
    case .piSessions: IndexedSession.self
    case .piSessionStates: SessionState.self
    case .agentCatalogs: AgentCatalog.self
    case .deliveryRequests: DeliveryRequest.self
    case .directoryBindings: DirectoryBinding.self
    case .piMessages: ChatMessage.self
    case .previews: PreviewItem.self
    case .accountQuotas: AccountQuota.self
    case .cueMessages: CueMessage.self
    case .cueLines: CueMemoryLine.self
    case .cueProfile: CueProfile.self
    case .cueState: CueState.self
    case .macPresence: MacPresence.self
    case .macAgents: MacAgents.self
    case .agentLibraries: AgentLibrary.self
    case .agentLibraryFiles: LibraryFileText.self
    case .sessionViewers: Viewer.self
    case .activityDestinations: ActivityDestination.self
    case .thumbs: Thumb.self
    case .folderCopies: FolderCopy.self
    case .tokenDays: TokenTally.self
    case .marks, .projectDirectories, .writeCounter, .syncRecords: nil
    }
  }

  var fields: [Field] { self == .marks ? Mark.columns.fields : record?.fields ?? [] }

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
  /// 取出的几行里，有一样由别的表说了算的在这里补上
  static func completed(_ rows: [Self], from store: isolated CueStore) throws -> [Self]
}

extension Record {
  static var selection: String { columns.names.joined(separator: ", ") }
  static func completed(_ rows: [Self], from store: isolated CueStore) throws -> [Self] { rows }

  init(row: Row) { self.init(row: RecordRow(row)) }

  static var fields: [Field] { columns.fields }

  /// 开库时把声明与 `init(row:)` 对一遍：每列取样本值读成一条记录，读了没声明的列、同一列声明两次，当场带着表名、列名停下，
  /// 不等第一次读这张表。走不到的分支里读的列查不出（如 `turnOpener` 为空时不读 turnByCue）。
  static func checkDeclaration() { _ = Self(row: RecordRow(samples: columns.samples)) }

  var bindings: [SQLValue] { Self.columns.values(of: self) }
}
