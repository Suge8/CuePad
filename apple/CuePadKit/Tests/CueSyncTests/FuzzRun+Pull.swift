import CloudKit
import CueStore
import Foundation
import Synchronization

@testable import CueSync

extension FuzzRun {
  /// 一次拉取拆成几步走：每个请求发出前停一下、取回后交给拉取器落库前再停一下，中间能插进别的写、上传的挑批/到云/回复与重启，
  /// 同真机上拉取与上传各走各的网络请求。没在拉就开始一次；在拉就放行一步，等它停到下一处或结束。
  func pull(_ d: Int) async -> SyncPullResult?? {
    let device = devices[d]
    if device.pulling == nil {
      note(d, "开始拉取")
      devices[d].pulling = Task { [tap = device.tap, puller = device.puller] in await tap.run(puller) }
    }
    guard case .ended(let result) = await device.tap.steps.advance() else { return .none }
    devices[d].pulling = nil
    return .some(result)
  }

  /// 收尾时一次拉完（不再有故障，也就不会停在半路）。
  /// 一次拉取只往前走一页：接着拉到不欠，同 `CloudSync` 听着 `pageOwed` 接着叫。
  func pullThrough(_ d: Int) async -> SyncPullResult? {
    while true {
      guard let result = await pull(d) else { continue }
      if (try? await devices[d].coordinator.owesPage()) != true { return result }
    }
  }
}

/// 拉取那一路与检验之间的交接：拉取停在一处时检验才往下走，检验放行后等它停到下一处，同一时刻只有一边在动，同一种子每次走出一样的过程。
final class PullSteps: Sendable {
  enum Stop: Sendable {
    case paused
    case ended(SyncPullResult?)
  }

  private struct State {
    var parked: CheckedContinuation<Void, any Error>?
    var watcher: CheckedContinuation<Stop, Never>?
    var unseen: Stop?
  }

  private let state = Mutex(State())

  /// 拉取那一路：停下等放行。停着时进程被杀（拉取器 `stop` 取消它）就抛出，取回的不交给拉取器。
  func pause() async throws {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let watcher = state.withLock { state in
          state.parked = continuation
          let watcher = state.watcher.take()
          if watcher == nil { state.unseen = .paused }
          return watcher
        }
        watcher?.resume(returning: .paused)
      }
    } onCancel: {
      state.withLock { $0.parked.take() }?.resume(throwing: CancellationError())
    }
  }

  func end(_ result: SyncPullResult?) {
    let watcher = state.withLock { state in
      let watcher = state.watcher.take()
      if watcher == nil { state.unseen = .ended(result) }
      return watcher
    }
    watcher?.resume(returning: .ended(result))
  }

  /// 检验这边：拉取已停下或结束而还没看过就直接交回；不然放行停着的那一下，等它停到下一处或结束。
  func advance() async -> Stop {
    await withCheckedContinuation { continuation in
      let (seen, parked) = state.withLock { state -> (Stop?, CheckedContinuation<Void, any Error>?) in
        if let unseen = state.unseen.take() { return (unseen, nil) }
        state.watcher = continuation
        return (nil, state.parked.take())
      }
      if let seen { continuation.resume(returning: seen) }
      parked?.resume()
    }
  }
}

/// 一台设备的拉取器连云的那一头：每个请求停两下（`PullSteps`），记下拉到了什么。
struct Tap: ZoneChangeSource, @unchecked Sendable {
  let cloud: SimulatedCloud
  unowned let run: FuzzRun
  let device: Int
  let steps = PullSteps()

  func run(_ puller: ZonePuller) async {
    let result = try? await puller.pull()
    run.note(device, "拉取 \(result.map { "\($0)" } ?? "失败")")
    steps.end(result)
  }

  func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
    try await steps.pause()
    let batch: ZoneChangeBatch
    do {
      batch = try await cloud.changes(since: token, keys: keys)
    } catch {
      run.note(device, "拉取断开 \((error as? CKError)?.code.rawValue ?? 0)")
      throw error
    }
    run.note(device, "取回 \(batch.modifications.map { "\($0.recordID.recordName.prefix(8))@\($0.modifiedAt ?? 0)" }) 删 \(batch.deletions.map { $0.id.recordName.prefix(8) })\(batch.moreComing ? " 还有" : "")")
    try await steps.pause()
    run.note(device, "交给拉取器")
    return batch
  }

  func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] {
    try await steps.pause()
    let found = try await cloud.records(ids, keys: keys)
    run.note(device, "补拉取回 \(found.map { "\($0.recordID.recordName.prefix(8))@\($0.modifiedAt ?? 0)" })")
    try await steps.pause()
    run.note(device, "交给拉取器")
    return found
  }

  func records(of type: String, after cursor: Data?) async throws -> RecordPage { try await cloud.records(of: type, after: cursor) }
}
