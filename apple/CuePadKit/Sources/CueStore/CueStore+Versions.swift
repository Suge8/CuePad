import Foundation

extension CueStore {
  static let guards = """
    CREATE TEMP TABLE remoteCopy (active INTEGER NOT NULL);
    INSERT INTO remoteCopy VALUES (0);
    """ + Table.synced.map { table in
      """
      CREATE TEMP TRIGGER \(table.rawValue)_newerVersion AFTER UPDATE OF modifiedAt ON \(table.rawValue)
      WHEN new.modifiedAt <= old.modifiedAt AND (SELECT active FROM remoteCopy) = 0
      BEGIN UPDATE \(table.rawValue) SET modifiedAt = old.modifiedAt + 1 WHERE id = new.id; END;
      """
    }.joined(separator: "\n") + "\n" + editedAt

  /// 灵感的日期只跟着正文走：改了字记下那一刻，挪动、置顶、归档时记住原来的。本机写卡的每一条路都经过这里，同步来的照对方记的。
  private static let editedAt = """
    CREATE TEMP TRIGGER cards_editedAt AFTER UPDATE OF modifiedAt ON cards
    WHEN new.todoAt IS NULL AND (new.body IS NOT old.body OR old.editedAt IS NULL) AND (SELECT active FROM remoteCopy) = 0
    BEGIN UPDATE cards SET editedAt = CASE WHEN new.body IS NOT old.body THEN new.modifiedAt ELSE old.modifiedAt END WHERE id = new.id; END;
    """

  func copyingRemote(_ body: () throws -> Void) throws {
    try db.exec("UPDATE remoteCopy SET active = 1")
    try body()
    try db.exec("UPDATE remoteCopy SET active = 0")
  }
}
