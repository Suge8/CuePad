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
  /// Cue 自己交代出去、没办成的那条请求。
  public var request: UUID?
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

/// 告诉过 Cue 的变化到哪为止：没送到的话与做完的一步按写入序号，没动静的子代理按会话逐条记到哪一次停住（`stallsAt`）。Cue 自己做完的一步不算变化（`CueStore.finishTask`）。会话停下的不在内，它欠不欠去处另看事实（`CueStore.owedStops`）。
public struct CueMarks: Codable, Equatable, Sendable {
  public var writes: Int
  public var stalls: [String: Date]

  /// `stalls` 这个键旧版存过一个时刻，不再用。
  private enum CodingKeys: String, CodingKey { case writes = "sessions", stalls = "stalled" }

  public init(_ writes: Int, stalls: [String: Date] = [:]) {
    self.writes = writes
    self.stalls = stalls
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    writes = try values.decode(Int.self, forKey: .writes)
    stalls = try values.decodeIfPresent([String: Date].self, forKey: .stalls) ?? [:]
  }

  public func includes(_ change: CueChange) -> Bool {
    guard change.kind == .stalled, let session = change.session else { return change.seq <= writes }
    return stalls[session.sessionID].map { change.at <= $0 } ?? false
  }
}

/// 要告诉 Cue 的变化，与告诉过它之后的基线：同一次读出来，两样对得上。
public struct CueChanges: Equatable, Sendable {
  public var changes: [CueChange]
  public var told: CueMarks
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
