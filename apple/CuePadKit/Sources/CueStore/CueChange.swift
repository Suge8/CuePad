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
    /// 会话问 Cue，停下来等它回话（`CueDuty.Wait`）
    case asked
    /// 会话告诉 Cue 一件事，不等回话
    case told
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
  /// 要 Cue 给去处的那一停；问过它、这一停却归他的空着
  public var stop: CueStop?
  /// 它对 Cue 说的：告诉它的这一句，或停下前问它、它还没接过去的
  public var heard: [CueHeard] = []
  /// 它停着等的那条会话又停下了（`CueStore.wait`）
  public var arrival: CueArrival?
  /// Cue 自己交代出去、没办成的那条请求。
  public var request: UUID?
}

/// 等的那条会话怎么了。
public enum CueArrival: Equatable, Sendable {
  case stopped(SessionState)
  /// 记录已经不在
  case gone
}

/// 会话停下的一停。一次等回答里会接连问几句（`stateSince` 不变），每一问各是一停；它等的那条每停下一次，也各是一停（`arrived`）。
public struct CueStop: Hashable, Sendable {
  let session: String
  let since: Date
  let prompt: String?
  let arrived: Date?
}

extension SessionState {
  static let leftStops: [WorkState] = [.settled, .error, .interrupted]
  /// 他说的话没送到时停在这几处的算等他。在问他的另算在问他里
  static let strandedStops = leftStops + [.ended]

  func stop(after arrival: CueArrival?) -> CueStop {
    let arrived: Date? =
      switch arrival {
      case .stopped(let awaited): awaited.stateSince
      case .gone: .distantPast
      case nil: nil
      }
    return CueStop(session: sessionID, since: stateSince, prompt: state == .known(.waitingForUser) ? question?.promptID : nil, arrived: arrived)
  }
}

/// 告诉过 Cue 的变化到哪为止：没送到的话与做完的一步按写入序号，没动静的子代理按会话逐条记到哪一次停住（`stallsAt`）。Cue 自己做完的一步不算变化（`CueStore.finishTask`）。
/// 会话停下的不在内，它欠不欠去处另看事实（`CueStore.owed`）；会话对 Cue 说的也不在内，接没接过去记在那句话上（`CueStore.hear`）。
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
  public static let stallAfter: TimeInterval = 20 * 60

  /// 不在等子代理、没有在跑的子代理（只剩 Claude Code 的后台命令，它不报进展），或有在跑的不知道进展时刻，为 nil。
  public var stallsAt: Date? {
    guard runtimeState == .known(.delegating) else { return nil }
    let progress = subagents.filter(\.isRunning).map(\.progressAt)
    guard !progress.isEmpty, !progress.contains(nil) else { return nil }
    return progress.compactMap { $0 }.max()! + Self.stallAfter
  }
}
