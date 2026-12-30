import CueText
import Foundation

/// 一台 Mac 上一个项目的文件夹。
public struct FolderPlace: StoredJSON, Hashable, Sendable {
  public let project: UUID
  public let host: String

  public init(project: UUID, host: String) { (self.project, self.host) = (project, host) }
}

/// 手机此刻看着的一个项目文件夹（`Viewer.folder`）。包里没带内容的一份开着时，`path` 是它：那台 Mac 见了就送原件。
public struct FolderSight: StoredJSON, Hashable, Sendable {
  public let place: FolderPlace
  public let path: String?

  public init(_ place: FolderPlace, path: String? = nil) { (self.place, self.path) = (place, path) }
}

/// 项目的文件夹在手机上的那份。看是状态，改是命令：手机只报自己正看着哪个（`FolderSight`），那台 Mac 让这份是新的（`FolderKeeper`，只有它写）；
/// 改动经 `DeliveryMode.libraryEdit` 回去、写进文件，再照文件送来。在手机上打开过一次才有，没打开过的，内容不离开 Mac。
/// 内容分三段，后面的盖过前面的：底包、底包以后改的（这两包是附件，在 `packs`）、最新改的那一点（`top`，就在这条记录里，送得最快）。只带 git 不忽略的。
/// 同一个仓库另开的工作目录（git worktree），带上还没合进来的那几份，路径从项目文件夹走过去（`FolderFile.Kind.branch`）：对这份记录来说和别的文件一样。
public struct FolderCopy: Equatable, Sendable {
  public let place: FolderPlace
  public var packs: [String]
  public var top: Data
  public var originals: [FolderOriginal]
  /// 上一次没对成的原因：摆着的是更早那一版，或还什么都没有
  public var failure: String?
  public internal(set) var modifiedAt = Date.distantPast

  public init(_ place: FolderPlace, packs: [String] = [], top: Data = Data(), originals: [FolderOriginal] = []) {
    (self.place, self.packs, self.top, self.originals) = (place, packs, top, originals)
  }

  public func original(of file: FolderFile) -> FolderOriginal? { originals.first { $0.path == file.path && $0.stamp == file.stamp } }

  var attachmentKeys: [String] { packs + originals.compactMap(\.key) }
}

/// 包里没带内容的一份：原件登记成的附件，或送不了的原因。
public struct FolderOriginal: ListItem, Equatable {
  public let path: String
  public let stamp: Int
  public let key: String?
  public let failure: String?

  public init(path: String, stamp: Int, key: String? = nil, failure: String? = nil) { (self.path, self.stamp, self.key, self.failure) = (path, stamp, key, failure) }
}

extension FolderCopy: Record {
  static let table = Table.folderCopies
  static let columns = RecordColumns<FolderCopy>(
    .id(\.rowID), .plain("projectID", \.place.project), .plain("hostID", \.place.host), .plain("packs", \.packs), .encrypted("top", \.top),
    .encrypted("originals", \.originals), .encrypted("failure", \.failure), .plain("modifiedAt", \.modifiedAt),
  )
  private var rowID: UUID { Self.recordID(place) }
  init(row: RecordRow<FolderCopy>) {
    self.init(
      FolderPlace(project: row[\.place.project], host: row[\.place.host]), packs: row[\.packs], top: row[\.top], originals: row[\.originals])
    (failure, modifiedAt) = (row[\.failure], row[\.modifiedAt])
  }

  static func recordID(_ place: FolderPlace) -> UUID { DeterministicID.uuid("folder-copy/\(place.project.uuidString.lowercased())/\(place.host)") }
}

/// 一个文件夹该不该再对一遍：哪一样变了就对；手机上开着它时，隔一会儿就对（`FolderKeeper.watch`）。
public struct FolderCue: Equatable, Sendable {
  let directory: String
  /// 会话上次停下
  let settled: Date?
  /// 他上次来到手机或 iPad：在 Mac 上自己改的，这时送过去
  let arrived: Date?
  /// 手机上开着它，上次有动静的时刻
  public let viewed: Date?
  /// 正等着原件的那几份
  public let wanted: Set<String>
}

extension CueStore {
  public func folderCopy(_ place: FolderPlace) throws -> FolderCopy? { try find(FolderCopy.self, FolderCopy.recordID(place)) }

  /// 这台 Mac 上手机正看着的，和送出去过的
  public func folderCues(host: String) throws -> [UUID: FolderCue] {
    let sent = Set(try db.query("SELECT projectID FROM folderCopies WHERE hostID = ?", [host]) { $0.uuid(0) })
    let viewers = try select(Viewer.self, where: "device != ?", [host]), arrived = viewers.compactMap(\.arrivedAt).max()
    return try boundFolders().reduce(into: [:]) { cues, bound in
      let here = viewers.filter { $0.folder?.place == FolderPlace(project: bound.key, host: host) }
      guard !here.isEmpty || sent.contains(bound.key) else { return }
      let settled = try db.first("SELECT max(stateSince) FROM piSessionStates WHERE projectID = ?", [bound.key]) { $0.dateOrNil(0) } ?? nil
      cues[bound.key] = FolderCue(
        directory: bound.value, settled: settled, arrived: arrived, viewed: here.map(\.modifiedAt).max(), wanted: Set(here.compactMap(\.folder?.path)))
    }
  }

  /// 开在这个目录里的会话，最近那个叫什么
  public func sessionTitle(in directory: String) throws -> String? {
    try db.first("SELECT title FROM piSessions WHERE cwd = ?1 OR substr(cwd, 1, length(?1) + 1) = ?1 || '/' ORDER BY lastActivityAt DESC LIMIT 1", [directory]) { $0.text(0) }
  }

  /// 解了绑的不收：正在送的那一遍赶不到解绑后头去。
  /// 换下来的包当场删；换下来的原件别处可能也引着，由启动时的清扫收（`removeStrayFiles`）。
  public func recordFolder(_ copy: FolderCopy) throws -> FolderCopy {
    try write {
      guard try boundFolders()[copy.place.project] != nil else { throw AgentLibraryError.noFolder }
      let old = try folderCopy(copy.place)
      for key in copy.attachmentKeys { try registerAttachment(key) }
      var copy = copy
      copy.modifiedAt = max(stamp, (old?.modifiedAt ?? .distantPast).addingTimeInterval(0.001))
      try upsert(copy)
      try unregister(Set(old?.packs ?? []).subtracting(copy.packs))
      return copy
    }
  }

  /// 这一遍没对成；原因同上次一样的不再记。
  @discardableResult
  public func noteFolder(_ place: FolderPlace, failure: String) throws -> FolderCopy? {
    var copy = try folderCopy(place) ?? FolderCopy(place)
    guard copy.failure != failure else { return nil }
    copy.failure = failure
    return try recordFolder(copy)
  }

  /// 项目解了绑、进了回收站：送出去的那份连同里面点开过的原件一起收回来。
  public func dropUnboundFolders(host: String) throws {
    let bound = try boundFolders()
    let dropped = try select(FolderCopy.self, where: "hostID = ?", [host]).filter { bound[$0.place.project] == nil }
    guard !dropped.isEmpty else { return }
    try write {
      for copy in dropped { try db.run("DELETE FROM folderCopies WHERE id = ?", [FolderCopy.recordID(copy.place)]) }
      try unregister(Set(dropped.flatMap(\.attachmentKeys)).subtracting(referencedAttachments()))
    }
  }

  private func boundFolders() throws -> [UUID: String] {
    let kept = Set(try projects().map(\.id))
    return try projectDirectories().filter { kept.contains($0.key) }
  }

  private func unregister(_ keys: Set<String>) throws {
    for parts in keys.compactMap(AttachmentKey.parts) {
      try db.run("DELETE FROM attachments WHERE hash = ? AND format = ? AND registeredHere = 1", [parts.hash, parts.format])
    }
  }
}
