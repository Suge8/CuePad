import Foundation

/// 说出去的话。还没交到对方手上的，到没到服务器决定写「发送中」还是「已发送」（`CueStore.knowingReach`）；交到了的不再问，都算到了。
protocol AwaitsServer: Record {
  var id: UUID { get }
  var waits: Bool { get }
  var reachedServer: Bool { get set }
}

extension DeliveryRequest: AwaitsServer { var waits: Bool { isWithdrawable } }

extension CueMessage: AwaitsServer { var waits: Bool { author == .known(.you) && deliveredAt == nil } }

extension CueStore {
  public func holdsSpeech(_ id: UUID) throws -> Bool {
    try find(DeliveryRequest.self, id) != nil || find(CueMessage.self, id) != nil
  }

  public func cueLastYou() throws -> (id: UUID?, said: Date, delivered: Date?, reachedServer: Bool)? {
    let last = try db.first(
      """
      SELECT id, \(CueMessage.writtenAt), deliveredAt FROM cueMessages WHERE author = 'you' ORDER BY createdAt DESC, rowid DESC LIMIT 1
      """
    ) { (id: $0.text(0), said: $0.date(1), delivered: $0.dateOrNil(2)) }
    return try last.map { last in
      (UUID(uuidString: last.id), last.said, last.delivered, try last.delivered != nil || !reachedServer([last.id]).isEmpty)
    }
  }

  func knowingReach<R: Record>(_ rows: [R]) throws -> [R] {
    let waiting = rows.indices.filter { (rows[$0] as! any AwaitsServer).waits }
    guard !waiting.isEmpty else { return rows }
    let names = waiting.map { (rows[$0] as! any AwaitsServer).id.uuidString.lowercased() }, reached = try reachedServer(names)
    var rows = rows
    for (index, name) in zip(waiting, names) where !reached.contains(name) {
      var speech = rows[index] as! any AwaitsServer
      speech.reachedServer = false
      rows[index] = speech as! R
    }
    return rows
  }

  /// 这几条里推上去了的。只靠它们自己的记账行：别的记录推没推上去碰不到这次读取。
  private func reachedServer(_ names: [String]) throws -> Set<String> {
    try narrow(
      .syncRecords, column: "recordName", candidates: "pushedModifiedAt IS NOT NULL AND recordName IN (SELECT value FROM json_each(?))",
      arguments: [Self.idList(names)], to: { _ in true }
    ) { rows in
      Set(try db.query("SELECT recordName FROM syncRecords WHERE rowid IN (SELECT value FROM json_each(?))", [Self.idList(rows)]) { $0.text(0) })
    }
  }
}
