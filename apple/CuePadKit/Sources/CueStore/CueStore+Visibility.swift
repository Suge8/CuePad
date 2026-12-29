extension CueStore {
  static let cardVisible = """
    deletedAt IS NULL AND projectID IN (SELECT id FROM projects WHERE deletedAt IS NULL)
    """

  /// 归档文件夹只写它自己：里面的跟着不算在用。
  static let cardActive = "(\(cardVisible)) AND archivedAt IS NULL AND NOT \(filed(where: "f.archivedAt IS NOT NULL"))"

  /// 灵感在不在文件夹里只由它自己的 `folderID` 说了算：指着的文件夹没删、与它在同一个项目，才算放在里面，否则在墙上。
  /// 所以删除、恢复、归档文件夹都只写文件夹那一条。手上已有卡与文件夹时用 `IdeaFolder.holds`，是同一条规则。
  static func filed(where condition: String = "1") -> String {
    """
    (cards.folderID IS NOT NULL AND EXISTS (SELECT 1 FROM cards f WHERE f.id = cards.folderID AND f.projectID = cards.projectID
      AND f.folderAt IS NOT NULL AND f.deletedAt IS NULL AND \(condition)))
    """
  }

  static func taskOnBoard(_ alias: String? = nil) -> String {
    "\(taskKept(alias)) AND \(alias.map { "\($0)." } ?? "")archivedAt IS NULL"
  }

  /// 没删的任务，收进归档的也在。
  static func taskKept(_ alias: String? = nil) -> String {
    let c = alias.map { "\($0)." } ?? ""
    return """
      \(c)todoAt IS NOT NULL AND \(c)deletedAt IS NULL
        AND \(c)projectID NOT IN (SELECT id FROM projects WHERE deletedAt IS NOT NULL)
        AND \(notShadowed(alias))
      """
  }

  static let taskOpen = "completedAt IS NULL AND \(taskOnBoard())"

  static let taskDoneOnBoard = "completedAt IS NOT NULL AND \(taskOnBoard())"

  static let looseIdea = """
    todoAt IS NULL AND (parentID IS NULL OR parentID NOT IN (SELECT id FROM cards WHERE deletedAt IS NULL AND todoAt IS NOT NULL))
    """

  static let recentlyDone = "t.completedAt DESC, t.writeSeq DESC, t.id"

  static let notBlank = "TRIM(body, char(32, 9, 10, 13)) <> ''"
}
