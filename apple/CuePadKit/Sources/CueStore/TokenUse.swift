import Foundation

/// 请求模型用掉的 token。
public struct TokenCount: Codable, Equatable, Sendable {
  /// 新读的：没缓存的输入，加写进缓存的
  public var fresh = 0
  public var cached = 0
  public var output = 0

  public init(fresh: Int = 0, cached: Int = 0, output: Int = 0) { (self.fresh, self.cached, self.output) = (fresh, cached, output) }

  public var total: Int { fresh + cached + output }

  public static func += (a: inout TokenCount, b: TokenCount) { a = TokenCount(fresh: a.fresh + b.fresh, cached: a.cached + b.cached, output: a.output + b.output) }
}

/// 哪一天，按当地的历法：20261230。
public struct TokenDay: Hashable, Codable, Sendable {
  public let number: Int

  public init(_ date: Date, calendar: Calendar = .current) {
    let day = calendar.dateComponents([.year, .month, .day], from: date)
    number = day.year! * 10_000 + day.month! * 100 + day.day!
  }

  init(number: Int) { self.number = number }
}

/// 一个会话文件读到哪了、这一次读出来的用量。
public struct TokenFile: Sendable {
  public var path: String
  public var agent: AgentKind
  public var offset: UInt64
  /// 接着往下读要记得的（`TokenLines.Cursor`），这里不解
  public var cursor: Data
  public var days: [TokenDay: TokenCount]
  /// 从头读出的：换掉这个文件记过的；不是的加上去
  public var whole: Bool

  public init(path: String, agent: AgentKind, offset: UInt64 = 0, cursor: Data = Data(), days: [TokenDay: TokenCount], whole: Bool) {
    (self.path, self.agent, self.offset, self.cursor, self.days, self.whole) = (path, agent, offset, cursor, days, whole)
  }
}

/// 一台 Mac 上一家 Agent 一天用掉的，各端读它。由那台 Mac 的账（`tokenUse`）合出来，不单独改。
struct TokenTally: Equatable, Sendable {
  var hostID: String
  var agent: String
  var day: Int
  var count: TokenCount
  var modifiedAt: Date
}

extension TokenTally: Record {
  static let table = Table.tokenDays
  static let columns = RecordColumns<TokenTally>(
    .id(\.rowID), .plain("hostID", \.hostID), .plain("agent", \.agent), .plain("day", \.day),
    .encrypted("fresh", \.count.fresh), .encrypted("cached", \.count.cached), .encrypted("output", \.count.output), .plain("modifiedAt", \.modifiedAt),
  )
  private var rowID: UUID { DeterministicID.uuid("token-day/\(hostID)/\(agent)/\(day)") }
  init(row: RecordRow<TokenTally>) {
    self.init(
      hostID: row[\.hostID], agent: row[\.agent], day: row[\.day],
      count: TokenCount(fresh: row[\.count.fresh], cached: row[\.count.cached], output: row[\.count.output]), modifiedAt: row[\.modifiedAt])
  }
}

extension Schema {
  /// 用量的账，只在本机：每个会话文件每天用掉多少（`tokenUse`）、读到哪了（`tokenFiles`）。会话文件删了账还在。
  static let tokenLedger = """
    CREATE TABLE tokenFiles (path TEXT PRIMARY KEY NOT NULL, agent TEXT NOT NULL, offset INTEGER NOT NULL, cursor BLOB NOT NULL) STRICT, WITHOUT ROWID;
    CREATE TABLE tokenUse (
      path TEXT NOT NULL, day INTEGER NOT NULL, agent TEXT NOT NULL, fresh INTEGER NOT NULL, cached INTEGER NOT NULL, output INTEGER NOT NULL,
      PRIMARY KEY (path, day)
    ) STRICT, WITHOUT ROWID;
    """
}

extension CueStore {
  /// 这家的会话文件各读到哪了
  public func tokenFiles(of agent: AgentKind) throws -> [String: (offset: UInt64, cursor: Data)] {
    let rows = try db.query("SELECT path, offset, cursor FROM tokenFiles WHERE agent = ?", [agent.rawValue]) {
      ($0.text(0), (offset: UInt64($0.int(1)), cursor: $0.blobOrNil(2) ?? Data()))
    }
    return Dictionary(uniqueKeysWithValues: rows)
  }

  /// 读到哪与读出来的在同一笔里写：不会漏一截，也不会加两遍。
  public func recordTokens(_ files: [TokenFile], host: String) throws {
    try write {
      for file in files {
        if file.whole { try db.run("DELETE FROM tokenUse WHERE path = ?", [file.path]) }
        try db.run(
          "INSERT INTO tokenFiles VALUES (?, ?, ?, ?) ON CONFLICT(path) DO UPDATE SET offset = excluded.offset, cursor = excluded.cursor",
          [file.path, file.agent.rawValue, Int64(file.offset), file.cursor])
        for (day, count) in file.days {
          try db.run(
            """
            INSERT INTO tokenUse VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(path, day) DO UPDATE SET fresh = fresh + excluded.fresh, cached = cached + excluded.cached, output = output + excluded.output
            """, [file.path, day.number, file.agent.rawValue, count.fresh, count.cached, count.output])
        }
      }
      try settleTokenDays(host: host)
    }
  }

  /// 每天那一行一律从账里重新合：同步的那份被清掉、换了 iCloud 账号，下一次记账就补齐。
  private func settleTokenDays(host: String) throws {
    let known = Dictionary(uniqueKeysWithValues: try select(TokenTally.self, where: "hostID = ?", [host]).map { ("\($0.agent)/\($0.day)", $0.count) })
    let sums = try db.query("SELECT agent, day, SUM(fresh), SUM(cached), SUM(output) FROM tokenUse GROUP BY agent, day") {
      (agent: $0.text(0), day: Int($0.int(1)), count: TokenCount(fresh: Int($0.int(2)), cached: Int($0.int(3)), output: Int($0.int(4))))
    }
    for sum in sums where known["\(sum.agent)/\(sum.day)"] != sum.count {
      try upsert(TokenTally(hostID: host, agent: sum.agent, day: sum.day, count: sum.count, modifiedAt: stamp), updating: ["fresh", "cached", "output", "modifiedAt"])
    }
  }

  /// 这一天起每天用掉多少，几台 Mac、几家合在一起
  public func tokens(since date: Date) throws -> [TokenDay: Int] {
    let rows = try db.query("SELECT day, SUM(fresh + cached + output) FROM tokenDays WHERE day >= ? GROUP BY day", [TokenDay(date).number]) {
      (TokenDay(number: Int($0.int(0))), Int($0.int(1)))
    }
    return Dictionary(uniqueKeysWithValues: rows)
  }
}
