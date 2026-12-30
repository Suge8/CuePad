import Foundation
import Synchronization

/// 一份文件此刻在传得怎样，只由在传它的那一路说（`FileSender`、`FileFetcher`）；没在传、也没人等的没有。
public enum FileTransfer: Equatable, Sendable {
  case uploading(Double)
  case downloading(Double)
  /// 有人要、还没开始取：排着队、那台还没传完，或这时取不了（离线、没在同步，看 `SyncState`）。能取了自己开始
  case waiting
  /// 自己再试也没用：不再取，等他点了再试（`CloudSync.retryFile`），或 Agent 又要它
  case failed(FileFetchFailure)
}

/// 没在同步，等不起的那一方当场得到它。
public struct NotSyncing: LocalizedError {
  public init() {}
  public var errorDescription: String? { String(localized: "未在同步，无法下载 iCloud 里的文件") }
}

/// 这份文件自己的毛病。
public enum FileFetchFailure: Error, Equatable, Sendable {
  case damaged
  case gone
  /// 发过的附件到期清掉了（`AttachmentRetention`）
  case cleaned
  case refused(String)
}

extension FileFetchFailure: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .damaged: String(localized: "iCloud 里的文件已损坏，无法下载")
    case .gone: String(localized: "iCloud 里已没有这个文件")
    case .cleaned: String(localized: "附件已到期清理")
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

  func clear(_ key: String) {
    board.withLock { board in
      guard board.removeValue(forKey: key) != nil else { return }
      snapshots.yield(board)
    }
  }
}
