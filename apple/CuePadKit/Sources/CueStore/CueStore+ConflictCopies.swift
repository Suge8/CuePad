import Foundation

extension CueStore {
  /// 冲突副本的 id 由原卡与落败的正文定：同一段正文不论哪台、第几次比出来都是同一份；副本的正文还对得上 id，就是没被改过。
  static func conflictCopyID(of original: String, body: String) -> String {
    DeterministicID.uuid("conflict-copy/\(original)/\(body)").uuidString.lowercased()
  }

  /// 记下这次写入里新来或正文变了的卡，提交前看它与它的副本还要不要都留。
  /// 不设主键靠 `INSERT OR IGNORE` 去重：外层语句是 upsert（同步写入）时，触发器里的 OR IGNORE 让位给外层的冲突处理，重复就报错。
  static let conflictCopyChecks = """
    CREATE TEMP TABLE conflictCopyChecks (id TEXT NOT NULL);
    CREATE TEMP TRIGGER conflictCopyCardInserted AFTER INSERT ON main.cards
    BEGIN INSERT INTO conflictCopyChecks VALUES (NEW.id); END;
    CREATE TEMP TRIGGER conflictCopyCardChanged AFTER UPDATE OF body ON main.cards WHEN OLD.body IS NOT NEW.body
    BEGIN INSERT INTO conflictCopyChecks VALUES (NEW.id); END;
    """

  /// 正文与原卡现在的正文一样、自己又没被改过的副本收回：落败的那段后来又在原卡上胜出了，留着就是两份一样的字。
  /// 各台按同样的字段各自算，结果一样；收回是删除，照常同步出去。
  func collectSettledConflictCopies() throws {
    let touched = try db.query("SELECT DISTINCT id FROM conflictCopyChecks") { $0.text(0) }
    guard !touched.isEmpty else { return }
    try db.run("DELETE FROM conflictCopyChecks")
    var candidates: Set<String> = []
    let rows = try db.query("SELECT id, body, conflictOf FROM cards WHERE id IN (SELECT value FROM json_each(?))", [JSONColumn.encode(touched)]) {
      (id: $0.text(0), body: $0.text(1), original: $0.textOrNil(2))
    }
    for row in rows {
      candidates.insert(Self.conflictCopyID(of: row.id, body: row.body))
      if row.original != nil { candidates.insert(row.id) }
    }
    let settled = try db.query(
      """
      SELECT c.id, c.conflictOf, c.body FROM cards c JOIN cards o ON o.id = c.conflictOf
      WHERE c.id IN (SELECT value FROM json_each(?)) AND c.body = o.body
      """, [JSONColumn.encode(candidates.sorted())]
    ) { (id: $0.text(0), original: $0.text(1), body: $0.text(2)) }
    let ids = settled.filter { $0.id == Self.conflictCopyID(of: $0.original, body: $0.body) }.map(\.id)
    guard !ids.isEmpty else { return }
    _ = try purgeCards(where: "id IN (SELECT value FROM json_each(?))", [JSONColumn.encode(ids)])
  }
}
