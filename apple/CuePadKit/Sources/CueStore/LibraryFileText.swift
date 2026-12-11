import Foundation

public struct LibraryFileText: Equatable, Sendable {
  public var hostID: String
  public var path: String
  public var text: String
  public var modifiedAt: Date

  public init(hostID: String, path: String, text: String, modifiedAt: Date) {
    self.hostID = hostID
    self.path = path
    self.text = text
    self.modifiedAt = modifiedAt
  }

  public var hash: String { LibraryEdit.base(of: text) }

  public static func recordID(host: String, path: String) -> UUID { DeterministicID.uuid("agent-library-file/\(host)/\(path)") }
}

extension LibraryFileText: Record {
  static let table = Table.agentLibraryFiles
  static let columns = RecordColumns<LibraryFileText>(
    .id(\.rowID), .plain("hostID", \.hostID), .encrypted("path", \.path), .encrypted("hash", \.hash), .encrypted("text", \.text),
    .plain("modifiedAt", \.modifiedAt),
  )
  private var rowID: UUID { Self.recordID(host: hostID, path: path) }
  init(row: RecordRow<LibraryFileText>) {
    self.init(hostID: row[\.hostID], path: row[\.path], text: row[\.text], modifiedAt: row[\.modifiedAt])
  }
}
