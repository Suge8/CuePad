import Foundation
import Synchronization

final class Subscriptions: Sendable {
  struct Subscriber: Sendable {
    var reads: Reads
    var scopes: [Table: [RowScope]]
    let signal: AsyncStream<Void>.Continuation

    func depends(on table: Table) -> Bool { reads[table] != nil || scopes[table] != nil }
  }

  private struct State {
    var subscribers: [UUID: Subscriber] = [:]
    var commits = 0
    var recent: [(commit: Int, tables: Set<Table>)] = []
  }

  private static let recentLimit = 64
  private let state = Mutex(State())

  var commits: Int { state.withLock(\.commits) }

  func add(_ signal: AsyncStream<Void>.Continuation, reading reads: Reads, scopes: [Table: [RowScope]], since: Int?) -> UUID {
    let token = UUID()
    let stale = state.withLock {
      $0.subscribers[token] = Subscriber(reads: reads, scopes: scopes, signal: signal)
      return since != $0.commits
    }
    if stale { signal.yield() }
    return token
  }

  func remove(_ token: UUID) { _ = state.withLock { $0.subscribers.removeValue(forKey: token) } }

  func committed(_ tables: Set<Table>) -> [Subscriber] {
    state.withLock {
      $0.commits += 1
      $0.recent.append(($0.commits, tables))
      if $0.recent.count > Self.recentLimit { $0.recent.removeFirst() }
      return $0.subscribers.values.filter { subscriber in tables.contains(where: subscriber.depends) }
    }
  }

  func settle(_ token: UUID, reading reads: Reads, scopes: [Table: [RowScope]], since before: Int) {
    let signal: AsyncStream<Void>.Continuation? = state.withLock {
      guard $0.subscribers[token] != nil else { return nil }
      $0.subscribers[token]?.reads = reads
      $0.subscribers[token]?.scopes = scopes
      guard $0.commits != before, let subscriber = $0.subscribers[token] else { return nil }
      let later = $0.recent.drop { $0.commit <= before }
      let covered = later.first?.commit == before + 1
      return !covered || later.contains { $0.tables.contains(where: subscriber.depends) } ? subscriber.signal : nil
    }
    signal?.yield()
  }
}
