import Foundation

/// 停着的会话在等的那一条。
public struct CueHandoff: Equatable, Sendable {
  public let session: UUID
  public let name: String
}

/// 为什么不能让它等。
public enum CannotWait: Equatable, Sendable {
  /// 在提问、出错、被打断或已结束
  case notResting
  /// 别的会话叫来帮忙的：停下就是交回
  case helping
  /// 等的那条已经结束，不会再停下
  case over
  /// 等的那条自己在等它
  case circular
}

/// Cue 让一条停着的会话等另一条（`CueLeft.Wait`）：不算等他；另一条再停下时带着结果叫醒 Cue（`owed`），不靠谁记得来说一声。
extension CueStore {
  /// 交回另一条此刻的样子（Cue 看过的就是这一停），与它问过 Cue 的话：让它等，就是这几句的着落。
  public func wait(_ sessionID: String, on other: String) throws -> (awaited: SessionState, asked: [String]) {
    try write {
      guard let session = try sessionState(sessionID), let awaited = try sessionState(other) else { throw CueStoreError.notFound }
      let duty = try cueAssignment()
      if let why = try cannotWait(session, on: awaited, duty) { throw CueStoreError.cannotWait(session.title, why) }
      let asked = duty.asks[sessionID] ?? []
      try take(asked.map(\.id))
      let work = duty.hisFirst(session, at: timing.now()) ? nil : session.turnOpener?.delivery
      try putLeft([
        CueLeft(sessionID: sessionID, since: duty.leftByCue(session) ? session.stateSince : stamp, waits: .init(on: other, seen: awaited.rested, work: work))
      ])
      return (awaited, asked.map(\.text))
    }
  }

  private func cannotWait(_ session: SessionState, on awaited: SessionState, _ duty: CueDuty) throws -> CannotWait? {
    if session.calledBy != nil { return .helping }
    guard session.state == .known(.settled) || session.state.isWorking else { return .notResting }
    if try over(awaited) { return .over }
    var next: SessionState? = awaited, passed: Set<String> = []
    while let step = next, passed.insert(step.sessionID).inserted {
      if step.sessionID == session.sessionID { return .circular }
      next = try duty.waiting(step).flatMap { try sessionState($0.on) }
    }
    return nil
  }

  /// 它在等、还没等到的那条。Cue 一对它说话就不等了（`insertDelivery`）。
  public func awaited(by sessionID: String) throws -> SessionState? {
    guard let session = try sessionState(sessionID), let wait = try cueAssignment().waiting(session), try arrival(wait) == nil else { return nil }
    return try sessionState(wait.on)
  }

  /// 等到了：那条做完、出错、休眠了，或没了。
  func arrival(_ wait: CueLeft.Wait) throws -> CueArrival? {
    guard let awaited = try sessionState(wait.on) else { return .gone }
    return try over(awaited) || awaited.rested.map { $0.stored != wait.seen?.stored } == true ? .stopped(awaited) : nil
  }

  /// 结束了，也没有话正去叫醒它：不会再停下。
  private func over(_ session: SessionState) throws -> Bool { try session.state == .known(.ended) && pending(for: session).isEmpty }

  public func handoffs(_ states: [SessionState], _ duty: CueDuty?) throws -> [String: CueHandoff] {
    var waits: [String: String] = [:]
    for state in states { if case .session(let other)? = duty?.wait(of: state) { waits[state.sessionID] = other.on } }
    guard !waits.isEmpty else { return [:] }
    let awaited = try select(
      SessionState.self, where: "sessionID IN (SELECT value FROM json_each(?))", [JSONColumn.encode(Set(waits.values).sorted())], selection: SessionState.listed)
    let named = try names(of: awaited), places = Dictionary(awaited.map { ($0.sessionID, $0) }) { first, _ in first }
    return waits.compactMapValues { other in places[other].map { CueHandoff(session: $0.id, name: named[other]?.title ?? $0.title) } }
  }
}
