import Foundation

public struct DirectoryBinding: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var projectID: UUID
  public var hostID: String
  public var folder: String
  public var macName: String
  public var createdAt: Date
  public var modifiedAt: Date

  public init(id: UUID, projectID: UUID, hostID: String, folder: String, macName: String = MacAgents.unnamed, createdAt: Date, modifiedAt: Date
  ) {
    self.id = id
    self.projectID = projectID
    self.hostID = hostID
    self.folder = folder
    self.macName = macName
    self.createdAt = createdAt
    self.modifiedAt = modifiedAt
  }

  static func recordID(project: UUID, host: String) -> UUID { DeterministicID.uuid("directory-binding/\(project.uuidString.lowercased())/\(host)") }
}

/// 项目在哪台 Mac 上绑定了代码目录：每个 (projectID, hostID) 一条，只有目录末段名（完整路径在本机表 projectDirectories）。
extension DirectoryBinding: Record {
  static let table = Table.directoryBindings
  static let columns = RecordColumns<DirectoryBinding>(
    .id(\.id), .plain("projectID", \.projectID), .plain("hostID", \.hostID), .encrypted("folder", \.folder),
    .plain("createdAt", \.createdAt), .plain("modifiedAt", \.modifiedAt),
  )
  static let macNameSQL = MacAgents.nameSQL(host: "directoryBindings.hostID")
  static var selection: String { (columns.names + ["\(macNameSQL) AS macName"]).joined(separator: ", ") }
  init(row: RecordRow<DirectoryBinding>) {
    self.init(
      id: row[\.id], projectID: row[\.projectID], hostID: row[\.hostID], folder: row[\.folder], macName: MacAgents.shownName(row.extra("macName")),
      createdAt: row[\.createdAt], modifiedAt: row[\.modifiedAt])
  }
}
