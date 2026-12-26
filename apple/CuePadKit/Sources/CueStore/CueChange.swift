import CueText
import Foundation

public struct CueChange: Equatable, Sendable {
  public enum Kind: String, Codable, Sendable, CaseIterable {
    case settled
    case waitingForUser
    case failed
    case undelivered
    case done
    case stalled
  }

  public var kind: Kind
  public var task: Card?
  public var leaf: Card?
  public var session: SessionState?
  public var at: Date
  public var seq: Int
  public var detail: String?
  public var recap: Recap?
  public var interrupted = false
  public var tier: CueTier?
  public var stop: CueStop?
}

/// 会话停下的一停。一次等回答里会接连问几句（`stateSince` 不变），每一问各是一停。
public struct CueStop: Hashable, Sendable {
  let session: String
  let since: Date
  let prompt: String?
}

extension SessionState {
  static let leftStops: [WorkState] = [.settled, .error, .interrupted]

  var stop: CueStop { CueStop(session: sessionID, since: stateSince, prompt: state == .known(.waitingForUser) ? question?.promptID : nil) }
}

/// Cue 上次醒来看到哪：没送到的话、做完的一步、没动静的子代理。会话停下的不在内，它欠不欠去处另看事实（`CueStore.owedStops`）。
public struct CueMarks: Codable, Equatable, Sendable {
  public var deliveries: Int
  public var tasks: Int
  public var stalls: Date?

  private enum CodingKeys: String, CodingKey { case deliveries = "sessions", tasks, stalls }

  public init(deliveries: Int, tasks: Int, stalls: Date? = nil) {
    self.deliveries = deliveries
    self.tasks = tasks
    self.stalls = stalls
  }

  public init(_ both: Int, stalls: Date? = nil) { self.init(deliveries: both, tasks: both, stalls: stalls) }
}

extension SessionState {
  /// 在干活的会话这么久没有动静，算卡住。
  public static let stallAfter: TimeInterval = 20 * 60

  /// 不在等子代理、没有在跑的子代理（只剩 Claude Code 的后台命令，它不报进展），或有在跑的不知道进展时刻，为 nil。
  public var stallsAt: Date? {
    guard runtimeState == .known(.delegating) else { return nil }
    let progress = subagents.filter(\.isRunning).map(\.progressAt)
    guard !progress.isEmpty, !progress.contains(nil) else { return nil }
    return progress.compactMap { $0 }.max()! + Self.stallAfter
  }
}
