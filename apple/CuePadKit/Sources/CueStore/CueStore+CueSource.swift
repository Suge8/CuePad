import Foundation

extension CueStore {
  /// 这几条投送里不是他说的那几条是谁说的：请求清理掉之后按发送记录认。
  public func deliveryOrigins(among deliveries: some Sequence<UUID>) throws -> [UUID: DeliveryOrigin] {
    let ids = Set(deliveries)
    guard !ids.isEmpty else { return [:] }
    let rows = try db.query(
      """
      SELECT id, origin FROM deliveryRequests WHERE id IN (SELECT value FROM json_each(?1)) AND origin IS NOT NULL
      UNION ALL
      SELECT deliveryID, origin FROM sendRecords
      WHERE deliveryID IN (SELECT value FROM json_each(?1)) AND origin IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM deliveryRequests WHERE id = sendRecords.deliveryID)
      """, [Self.idList(ids)]
    ) { row in DeliveryOrigin(rawValue: row.text(1)).map { (row.uuid(0), $0) } }
    return Dictionary(rows.compactMap { $0 }) { first, _ in first }
  }

  func requireRuntime(_ state: SessionState) throws {
    if state.state == .known(.ended) || state.state == .known(.interrupted) { return }
    guard state.state.known != nil, try runtimeIsConfirmed(state, at: timing.now()) else {
      if let mac = state.offlineMac { throw CueStoreError.macOffline(state.title, mac) }
      throw CueStoreError.sessionUnconfirmed(state.title)
    }
  }

  func checkCueCanSpeak(in state: SessionState) throws {
    try requireRuntime(state)
    if state.state == .known(.ended) || state.state == .known(.interrupted) { return }
    guard state.state.known?.hasPendingWork == true else { return }
    switch state.turnOpener?.cue {
    case true: return
    case false:
      throw CueStoreError.cannotSpeakNow(state.title, state.askedBy == nil ? "正在跑他发起的一轮，现在说会打断它" : "正在答别的会话问它的话，现在说会打断它")
    case nil: throw CueStoreError.turnSourceUnconfirmed(state.title)
    }
  }
}
