import Foundation

extension SyncCoordinator {
  /// 全区扫描（`ZonePuller.scanPage`）走到哪了，每落一页存一次（`scanned`）：App 被切走、划掉、断网后再来接着下一页，不从头。
  /// 手机上一次前台常常只有几秒，进度只能按"一个请求"存：攒到整遍走完才存的，库大了永远走不完。
  struct ZoneScan: Codable {
    var token: Data?
    var landed = 0
    /// 开始时本机记着"云端有"的条数，拿来估走了几成：云端一共多少条问不到。新设备是 0，估不出。
    var expected: Int
  }

  /// 存下的那一遍读不出的当没有，从头再扫。没记着照哪些列拉的（`pulledFieldsKey`）也一样：旧版扫完才记，它扫到一半的，之前落的页缺哪些列不知道。
  func scanInProgress() async throws -> ZoneScan? {
    guard let stored = try await store.syncState(Self.scanKey), try await store.syncState(Self.pulledFieldsKey) != nil else { return nil }
    return try? JSONDecoder().decode(ZoneScan.self, from: stored)
  }

  /// 本机记着"云端有"的先都标成还没扫到，扫完还标着的就是别处删了的（`finishScan`）。
  /// 从没拉过的一并记下照这一版的列拉：扫到一半升级、列多了，接着扫完，之前落的页缺的列随后按表补（`ZonePuller.fillPage`），不从头来。
  func beginScan() async throws -> ZoneScan {
    let scan = ZoneScan(expected: try await store.beginZoneScan())
    var begun: [String: Data?] = [Self.scanKey: try JSONEncoder().encode(scan)]
    if try await store.syncState(Self.pulledFieldsKey) == nil { begun[Self.pulledFieldsKey] = Self.encode(Self.syncedFields) }
    try await store.setSyncState(begun)
    return scan
  }

  /// 扫到的一页落库之后：先划掉"还没扫到"再存走到哪。断在中间，下次从上一页的令牌重取这一页，不会有扫到了却没划掉的。
  func scanned(_ page: ZoneChangeBatch, _ scan: ZoneScan) async throws {
    try await store.markSeen(page.modifications.map(\.recordID.recordName))
    try await store.setSyncState(Self.scanKey, try JSONEncoder().encode(scan))
    if page.moreComing { show(scan) }
  }

  /// 走了几成：一页就扫完的中间没有可报的；没扫完不到 100%，同一条扫描途中又改过会再来一次，算出来可能过头。
  func show(_ scan: ZoneScan) {
    guard scan.expected > 0, scan.landed > 0 else { return }
    facts.catchUpProgress = min(Double(scan.landed) / Double(scan.expected), 0.99)
  }

  /// 扫完：还标着没扫到的，云端已经没有，照别处删了落；从这里起有了令牌。
  /// 交回删没删掉什么。断在删与记账之间，下次从存下的最后一页再走到这里，重做无害。
  func finishScan(at token: Data) async throws -> Bool {
    let gone = try await store.unseenRecords()
    if !gone.isEmpty { try await pulled([], gone.map { (recordID($0.id), $0.table.rawValue) }) }
    try await store.setSyncState([ZonePuller.tokenKey: token, Self.scanKey: nil])
    facts.reconciled = true
    return !gone.isEmpty
  }
}
