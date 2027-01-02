import Foundation

/// 从 iCloud 下载了多少，按记录类型；附件的原件另算一类。
public typealias Downloads = [String: Download]

public struct Download: Codable, Equatable, Sendable {
  public var count: Int
  /// 内容的字节，不含 CloudKit 给每条记录、每个请求加的那些
  public var bytes: Int

  public init(count: Int, bytes: Int) { (self.count, self.bytes) = (count, bytes) }

  public static func + (one: Self, other: Self) -> Self { Self(count: one.count + other.count, bytes: one.bytes + other.bytes) }
}

/// 每天一行，键是 `downloads:2027-01-02`（本机的日子）。与拉取走到哪（令牌）同一笔写，不为它多写一次库。
/// 系统的每日用量（诊断里的那一份）隔天才交来，交来时并进去；系统会把交过的几天再交一遍，所以留一个月，不取完就删。
extension CueStore {
  private static let downloadsKey = "downloads:", daysKept = 31

  private static func downloadsKey(_ day: Date) -> String {
    downloadsKey + Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(day)
  }

  /// 读不出的那天从零记起：它和令牌同一笔写，为它出错的话同步就停在这一天。
  private static func read(_ day: Data) -> Downloads? { logged("当天的下载计数读不出") { try JSONDecoder().decode(Downloads.self, from: day) } }

  func addDownloads(_ downloads: Downloads) throws {
    let now = timing.now(), key = Self.downloadsKey(now), known = try syncState(key), day = known.flatMap(Self.read) ?? [:]
    try putSyncState(key, try JSONEncoder().encode(day.merging(downloads, uniquingKeysWith: +)))
    guard known == nil, let oldest = Calendar.current.date(byAdding: .day, value: -Self.daysKept, to: now) else { return }
    try db.run("DELETE FROM syncState WHERE key >= ? AND key < ?", [Self.downloadsKey, Self.downloadsKey(oldest)])
  }

  /// 从 `start` 那天起、到 `end` 为止（不含）的几天合计。
  public func downloads(from start: Date, to end: Date) throws -> Downloads {
    try db.query("SELECT value FROM syncState WHERE key >= ? AND key < ?", [Self.downloadsKey(start), Self.downloadsKey(end)]) { $0.blobOrNil(0) }
      .compactMap { $0.flatMap(Self.read) }
      .reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) }
  }
}
