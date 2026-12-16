import CryptoKit
import Foundation

extension SyncCoordinator {
  /// 全区扫描（`ZonePuller.scan`）走到哪了，每落一页存一次（`scanned`）：App 被切走、划掉、断网后再来接着下一页，不从头。
  /// 手机上一次前台常常只有几秒，进度只能按"一个请求"存：攒到整遍走完才存的，库大了永远走不完。
  struct ZoneScan: Codable {
    /// 开始时这一版同步的全部列（`fieldsDigest`）。中途升级、列多了，之前落的页没带新的列：对不上就从头再扫。
    var fields = SyncCoordinator.fieldsDigest
    var token: Data?
    var landed = 0
    /// 开始时本机记着"云端有"的条数，拿来估走了几成：云端一共多少条问不到。新设备是 0，估不出。
    var expected: Int
  }

  private static let fieldsDigest = SHA256.hash(data: encode(syncedFields)).map { String(format: "%02x", $0) }.joined()

  /// 存下的那一遍读不出、或不是这一版的列开始的，都当没有，从头再扫。
  func scanInProgress() async throws -> ZoneScan? {
    guard let stored = try await store.syncState(Self.scanKey), let scan = try? JSONDecoder().decode(ZoneScan.self, from: stored) else { return nil }
    return scan.fields == Self.fieldsDigest ? scan : nil
  }

  /// 从没拉过（或令牌作废了）的，本机记着"云端有"的先都标成还没扫到，扫完还标着的就是别处删了的（`finishScan`）。
  /// 令牌还在的（升级后补列）不标：别处删的照常从变更里来。
  func beginScan() async throws -> ZoneScan {
    let scan = ZoneScan(expected: try await store.beginZoneScan(marking: try await store.syncState(ZonePuller.tokenKey) == nil))
    try await store.setSyncState(Self.scanKey, try JSONEncoder().encode(scan))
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

  /// 扫完：还标着没扫到的，云端已经没有，照别处删了落；从没拉过的从这里起有了令牌；这一版的列都拉过了，扫描不再欠着。
  /// 交回删没删掉什么。断在删与记账之间，下次从存下的最后一页再走到这里，重做无害。
  func finishScan(at token: Data) async throws -> Bool {
    let gone = try await store.unseenRecords()
    if !gone.isEmpty { try await pulled([], gone.map { (recordID($0.id), $0.table.rawValue) }) }
    var settled: [String: Data?] = [Self.pulledFieldsKey: Self.encode(Self.syncedFields), Self.scanKey: nil]
    if try await store.syncState(ZonePuller.tokenKey) == nil { settled[ZonePuller.tokenKey] = token }
    try await store.setSyncState(settled)
    facts.reconciled = true
    return !gone.isEmpty
  }
}
