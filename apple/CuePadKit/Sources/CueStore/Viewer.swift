import Foundation

public struct Viewer: Equatable, Sendable {
  public var device: String
  public var sessionIDs: Set<String>
  public var cue: Bool
  public var folder: FolderSight? = nil
  public var modifiedAt: Date
  public var arrivedAt: Date? = nil

  public static func recordID(device: String) -> UUID { DeterministicID.uuid("session-viewer/\(device)") }
}

/// 每台设备自己写：此刻开着哪些会话、哪个项目文件夹、开没开着 Cue 页、他最近一次来到这台的时刻（提示到不到他）。
extension Viewer: Record {
  static let table = Table.sessionViewers
  static let columns = RecordColumns<Viewer>(
    .id(\.rowID), .plain("device", \.device), .plain("sessionIDs", \.sortedSessionIDs), .plain("modifiedAt", \.modifiedAt),
    .plain("cue", \.cue, nullable: true), .plain("arrivedAt", \.arrivedAt), .encrypted("folder", \.folder),
  )
  private var rowID: UUID { Self.recordID(device: device) }
  private var sortedSessionIDs: [String] { sessionIDs.sorted() }
  init(row: RecordRow<Viewer>) {
    self.init(
      device: row[\.device], sessionIDs: Set(row[\.sortedSessionIDs]), cue: row.optional(\.cue) ?? false, folder: row[\.folder], modifiedAt: row[\.modifiedAt],
      arrivedAt: row[\.arrivedAt])
  }
}

extension CueStore {
  func watchedOnMac(_ opens: (Viewer) -> Bool) throws -> Bool {
    try viewing().contains { try opens($0) && macOnline($0.device) }
  }

  @discardableResult
  public func recordViewing(device: String, sessionIDs: Set<String>, cue: Bool, folder: FolderSight? = nil) throws -> UUID? {
    try write {
      let id = Viewer.recordID(device: device)
      let current = try find(Viewer.self, id)
      guard current.map({ $0.sessionIDs != sessionIDs || $0.cue != cue || $0.folder != folder }) ?? (!sessionIDs.isEmpty || cue || folder != nil) else { return nil }
      try upsert(Viewer(device: device, sessionIDs: sessionIDs, cue: cue, folder: folder, modifiedAt: stamp),
        updating: ["sessionIDs", "cue", "folder", "modifiedAt"])
      return id
    }
  }

  public func arrive(device: String) throws {
    try write {
      let id = Viewer.recordID(device: device)
      let latest = try db.first("SELECT max(arrivedAt) FROM sessionViewers") { $0.dateOrNil(0) }.flatMap(\.self)
      let now = stamp
      let at = latest.map { max(now, $0.addingTimeInterval(0.001)) } ?? now
      let current = try find(Viewer.self, id)
      try upsert(
        Viewer(device: device, sessionIDs: current?.sessionIDs ?? [], cue: current?.cue ?? false, folder: current?.folder, modifiedAt: at, arrivedAt: at),
        updating: ["arrivedAt", "modifiedAt"])
    }
  }

  public func leftFor(device: String) throws -> Bool {
    try db.first(
      """
      SELECT 1 FROM sessionViewers WHERE device != ?1 AND arrivedAt > coalesce((SELECT arrivedAt FROM sessionViewers WHERE device = ?1), -1) LIMIT 1
      """, [device]) { _ in true } ?? false
  }

  private func viewing() throws -> [Viewer] { try select(Viewer.self, where: "json_array_length(sessionIDs) > 0 OR cue", [], orderBy: "id") }
}
