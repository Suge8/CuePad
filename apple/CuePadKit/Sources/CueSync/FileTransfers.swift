import Foundation
import Synchronization

/// 一份文件此刻在传得怎样，只由在传它的那一路说（`FileSender`、`FileFetcher`）；没在传、也没人等的没有。
public enum FileTransfer: Equatable, Sendable {
  case uploading(Double)
  /// 0 含排着队、那台还没传完
  case downloading(Double)
  /// 连不上，连上了自己接着取
  case offline
  /// 自己再试也没用：不再取，等他点了再试（`CloudSync.retryFile`），或 Agent 又要它
  case failed(FileFetchFailure)
}

public enum FileFetchFailure: Error, Equatable, Sendable {
  case notSyncing
  case damaged
  case gone
  case refused(String)
}

extension FileFetchFailure: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .notSyncing: String(localized: "未在同步，无法下载 iCloud 里的文件")
    case .damaged: String(localized: "iCloud 里的文件已损坏，无法下载")
    case .gone: String(localized: "iCloud 里已没有这个文件")
    case .refused(let reason): String(localized: "iCloud 拒绝了下载：\(reason)")
    }
  }
}

/// 回调很密（CloudKit 约 0.26 秒一次），每个文件只在多走了一成的百分之一或开始、结束时给出新快照，订阅的界面不跟着每个回调重画。
final class TransferBoard: Sendable {
  private let board = Mutex<[String: FileTransfer]>([:])
  private let snapshots = Broadcast(latest: [String: FileTransfer]())
  static let step = 0.01

  var stream: AsyncStream<[String: FileTransfer]> { snapshots.stream() }

  func set(_ key: String, _ next: FileTransfer) {
    board.withLock { board in
      if let last = board[key], Self.same(last, next) { return }
      board[key] = next
      snapshots.yield(board)
    }
  }

  private static func same(_ last: FileTransfer, _ next: FileTransfer) -> Bool {
    switch (last, next) {
    case (.uploading(let was), .uploading(let now)), (.downloading(let was), .downloading(let now)): was == now || abs(was - now) < step && now < 1
    default: last == next
    }
  }

  func failure(_ key: String) -> FileFetchFailure? {
    board.withLock { if case .failed(let failure) = $0[key] { failure } else { nil } }
  }

  /// 再同步上了：因为没在同步而没取成的，要的人可以再要。
  func resumed() {
    board.withLock { board in
      let kept = board.filter { $0.value != .failed(.notSyncing) }
      guard kept.count != board.count else { return }
      board = kept
      snapshots.yield(board)
    }
  }

  func clear(_ key: String) {
    board.withLock { board in
      guard board.removeValue(forKey: key) != nil else { return }
      snapshots.yield(board)
    }
  }
}
