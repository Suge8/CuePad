import Foundation
import Synchronization

final class Subscriptions: Sendable {
  struct Subscriber: Sendable {
    let token: UUID
    var reads: Reads
    var scopes: [Table: [RowScope]]
    let signal: AsyncStream<Void>.Continuation
    /// 叫醒它、还没被重读取走的最早一次提交
    var woken: Int?

    func depends(on table: Table) -> Bool { reads[table] != nil || scopes[table] != nil }
  }

  /// `changes`：说不全改了什么的为 nil，只知道动了哪几张表（别的进程写的，或其间夹着别的进程的写入）。
  struct Commit: Sendable {
    let number: Int
    let tables: Set<Table>
    let changes: Changes?
  }

  private struct State {
    var subscribers: [UUID: Subscriber] = [:]
    var commits = 0
    var recent: [Commit] = []
    /// 数到最后一次提交时，库是哪一版
    var landed: Revision?

    func after(_ commit: Int) -> [Commit]? {
      let later = recent.drop { $0.number <= commit }
      return commits == commit || later.first?.number == commit + 1 ? Array(later) : nil
    }

    mutating func wake(_ token: UUID, at commit: Int) -> AsyncStream<Void>.Continuation? {
      guard let subscriber = subscribers[token] else { return nil }
      subscribers[token]?.woken = min(subscriber.woken ?? commit, commit)
      return subscriber.signal
    }
  }

  private static let recentLimit = 64
  private let state = Mutex(State())

  var commits: Int { state.withLock(\.commits) }

  func add(_ signal: AsyncStream<Void>.Continuation) -> UUID {
    let token = UUID()
    state.withLock { $0.subscribers[token] = Subscriber(token: token, reads: [:], scopes: [:], signal: signal) }
    return token
  }

  func remove(_ token: UUID) { _ = state.withLock { $0.subscribers.removeValue(forKey: token) } }

  /// 数一次提交，交回它的号与读了这几张表的订阅；真被碰到的由调用方交给 `wake`。没碰到 `Table` 的不数，没有谁读得到它。
  func committed(_ tables: Set<Table>, _ changes: Changes?, at revision: Revision?) -> (commit: Int, subscribers: [Subscriber]) {
    state.withLock {
      $0.landed = revision
      guard !tables.isEmpty || changes == nil else { return ($0.commits, []) }
      $0.commits += 1
      $0.recent.append(Commit(number: $0.commits, tables: tables, changes: changes))
      if $0.recent.count > Self.recentLimit { $0.recent.removeFirst() }
      return ($0.commits, $0.subscribers.values.filter { subscriber in tables.contains(where: subscriber.depends) })
    }
  }

  /// 从 `before` 到 `revision`（读的人此刻看到的那一版）库里改了什么。说不全的为 nil：看到的不是数到最后的那一版（有谁刚提交、还没数到），
  /// 其间有说不全的，或记着的不够往回数。
  func changes(after before: Int, upTo revision: Revision) -> Changes? {
    state.withLock { state in
      guard state.landed == revision, let later = state.after(before) else { return nil }
      var changes = Changes()
      for commit in later {
        guard let known = commit.changes else { return nil }
        changes.formUnion(known)
      }
      return changes
    }
  }

  func wake(_ tokens: [UUID], at commit: Int) {
    let signals = state.withLock { state in tokens.compactMap { state.wake($0, at: commit) } }
    for signal in signals { signal.yield() }
  }

  /// 重读开始前：此刻数到的号与叫醒它的最早一次提交（取走）。号 ≤ 前者的提交都已落库、这次读得到。
  func take(_ token: UUID) -> (before: Int, woken: Int?) {
    state.withLock {
      defer { $0.subscribers[token]?.woken = nil }
      return ($0.commits, $0.subscribers[token]?.woken)
    }
  }

  /// 换上 `before` 那一刻读出的读取范围，交回那之后、换上之前数到的提交：它们没按这个范围认过，由调用方认。记着的不够往回数时为 nil。
  func settle(_ token: UUID, on basis: Basis, since before: Int) -> [Commit]? {
    state.withLock { state in
      state.subscribers[token]?.reads = basis.reads
      state.subscribers[token]?.scopes = basis.scopes
      return state.after(before)
    }
  }
}
