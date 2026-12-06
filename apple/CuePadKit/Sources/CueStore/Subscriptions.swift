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

  private struct State {
    var subscribers: [UUID: Subscriber] = [:]
    var commits = 0
    var recent: [(commit: Int, tables: Set<Table>)] = []

    mutating func wake(_ token: UUID, at commit: Int) -> AsyncStream<Void>.Continuation? {
      guard let subscriber = subscribers[token] else { return nil }
      subscribers[token]?.woken = min(subscriber.woken ?? commit, commit)
      return subscriber.signal
    }
  }

  private static let recentLimit = 64
  private let state = Mutex(State())

  var commits: Int { state.withLock(\.commits) }

  func add(_ signal: AsyncStream<Void>.Continuation, reading reads: Reads, scopes: [Table: [RowScope]], since: Int?) -> UUID {
    let token = UUID()
    let stale = state.withLock {
      let stale = since != $0.commits
      $0.subscribers[token] = Subscriber(token: token, reads: reads, scopes: scopes, signal: signal, woken: stale ? since.map { $0 + 1 } : nil)
      return stale
    }
    if stale { signal.yield() }
    return token
  }

  func remove(_ token: UUID) { _ = state.withLock { $0.subscribers.removeValue(forKey: token) } }

  /// 数一次提交，交回它的号与读了这几张表的订阅；真被碰到的由调用方交给 `wake`。
  func committed(_ tables: Set<Table>) -> (commit: Int, subscribers: [Subscriber]) {
    state.withLock {
      $0.commits += 1
      $0.recent.append(($0.commits, tables))
      if $0.recent.count > Self.recentLimit { $0.recent.removeFirst() }
      return ($0.commits, $0.subscribers.values.filter { subscriber in tables.contains(where: subscriber.depends) })
    }
  }

  func wake(_ subscribers: [Subscriber], at commit: Int) {
    let signals = state.withLock { state in subscribers.compactMap { state.wake($0.token, at: commit) } }
    for signal in signals { signal.yield() }
  }

  /// 重读开始前：此刻数到的号与叫醒它的最早一次提交（取走）。号 ≤ 前者的提交都已落库、这次读得到。
  func take(_ token: UUID) -> (before: Int, woken: Int?) {
    state.withLock {
      defer { $0.subscribers[token]?.woken = nil }
      return ($0.commits, $0.subscribers[token]?.woken)
    }
  }

  func settle(_ token: UUID, reading reads: Reads, scopes: [Table: [RowScope]], since before: Int) {
    let signal: AsyncStream<Void>.Continuation? = state.withLock { state in
      guard state.subscribers[token] != nil else { return nil }
      state.subscribers[token]?.reads = reads
      state.subscribers[token]?.scopes = scopes
      guard state.commits != before, let subscriber = state.subscribers[token] else { return nil }
      let later = state.recent.drop { $0.commit <= before }
      guard later.first?.commit == before + 1 else { return state.wake(token, at: before + 1) }
      guard let touched = later.first(where: { $0.tables.contains(where: subscriber.depends) }) else { return nil }
      return state.wake(token, at: touched.commit)
    }
    signal?.yield()
  }
}
