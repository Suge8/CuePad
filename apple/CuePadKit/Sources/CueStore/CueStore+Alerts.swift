import Foundation

public enum AlertSubject: Hashable, Sendable {
  case session(UUID, AlertKind)
  case cue

  public var kind: AlertKind {
    switch self {
    case .session(_, let kind): kind
    case .cue: .waitingForUser
    }
  }
}

public enum AlertPush: RawRepresentable, Hashable, Sendable {
  case alert(AlertKind)
  case wake

  static let wakeValue = "wake"

  public init?(rawValue: String) {
    if rawValue == Self.wakeValue { self = .wake } else if let alert = AlertKind(rawValue: rawValue) { self = .alert(alert) } else { return nil }
  }

  public var rawValue: String {
    switch self {
    case .alert(let alert): alert.rawValue
    case .wake: Self.wakeValue
    }
  }
}

extension CueStore {
  /// 一条提示怎么到你，各端只问这里：不归你是 nil；归你、你正在一台在线的 Mac 上开着那一页是 `.wake`
  /// （不另弹：那台 Mac 只响一声，别的 Mac 不出声，手机只被叫醒去拉）；其余 `.alert`，弹出来
  public func reach(_ subject: AlertSubject) throws -> AlertPush? {
    switch subject {
    case .cue: try watchedOnMac(\.cue) ? .wake : .alert(subject.kind)
    case .session(let id, let alert): try find(SessionState.self, id).flatMap { try push(alert, $0) }
    }
  }

  func push(_ alert: AlertKind, _ state: SessionState) throws -> AlertPush? {
    let cue = try cueDuty()
    let yours = switch alert {
    case .waitingForUser: try (state.asksYou(cue) || outages().contains { $0.asker?.id == state.id }) && !notEnding([state]).isEmpty
    case .awaitsReply: try state.awaitsReply(cue) && !notEnding([state]).isEmpty
    // 归 Cue、它睡着了接不了的才在停下时报；归他的等回答读到，报成 `.awaitsReply`
    case .settled: cue.shift == .asleep && cue.covers(state) && !state.settledForCaller
    }
    guard yours, try alert == .waitingForUser || !cueAssignment().stoppedByYou(state) else { return nil }
    return try watchedOnMac { $0.sessionIDs.contains(state.sessionID) } ? .wake : .alert(alert)
  }

  @discardableResult
  public func flagLeftToYou(_ left: CueLeft, host: String) throws -> UUID? {
    try write {
      guard var state = try sessionState(left.sessionID), state.hostID == host, left.holds(for: state) else { return nil }
      state.runtimeUntil = stamp
      guard let push = try push(state.leftAlert, state) else { return nil }
      try db.run(
        "UPDATE piSessionStates SET notify = ?1, modifiedAt = ?2 WHERE id = ?3 AND notify IS NULL",
        [push.rawValue, stamp, state.id])
      return db.changes > 0 ? state.id : nil
    }
  }
}
