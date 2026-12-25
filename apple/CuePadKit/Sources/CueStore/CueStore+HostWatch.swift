import Foundation

extension CueStore {
  /// 宿主的会话里，判定随别的东西变、却没有写入它们的：
  /// - 在问他、题归 Cue 答的（`waitsForCue`，读当下的值班状态与档位）：规则 A 的"Cue 正要答，先不动"。
  /// - 斜杠命令刚送到、还在等它开工的（`caughtUp`）：等过了宽限就算了结。说的话等的是状态变化，那是写入，不用跟。
  public struct HostWatch: Equatable, Sendable {
    public var waitingForCue: Set<String> = []
    public var catchingUp: Set<String> = []
  }

  /// 宿主 Mac 上的 App 起它，一直跟着 `HostWatch`（Cue 的 Mac 离线、送到之后的宽限都按到期时刻重读）：
  /// 掉出"题归 Cue 答"、还在问他的（他关掉 Cue、Cue 出错、Cue 的 Mac 离线、档位改了），题归他了，按一轮停下来问他那样重开（`reopenForYou`）再归位；
  /// 掉出"刚送到"的再归位。从 `initial`（之前读到的 `hostWatch`）比起；App 没开时发生的变化不在其中（那时这台 Mac 不在，启动时按 `need` 归位）。
  public nonisolated func followHostedSessions(from initial: HostWatch) async throws {
    guard let host else { return }
    var watched = initial
    for try await now in observe(after: initial, { try $0.hostWatch(on: host) }) {
      let handed = watched.waitingForCue.subtracting(now.waitingForCue)
      let caught = watched.catchingUp.subtracting(now.catchingUp)
      watched = now
      if !handed.isEmpty || !caught.isEmpty { try await rejudge(handedFromCue: handed, caughtUp: caught) }
    }
  }

  /// `host` 显式传：订阅重读走的是另一个不带宿主身份的读连接。只认停下来问他的那几行（`narrow`）：别的会话一轮里每一步改状态不叫它重读。
  public func hostWatch(on host: String) throws -> HostWatch {
    let duty = try cueDuty(), now = timing.now()
    let waiting = WorkState.waitingForUser.rawValue
    let asking = try narrow(.piSessionStates, column: "state", candidates: "+hostID = ? AND state = '\(waiting)'", arguments: [host], to: { $0 == waiting }) {
      try sessions($0)
    }
    let delivered = try select(
      DeliveryRequest.self,
      where: "hostID = ? AND mode = '\(DeliveryMode.command.rawValue)' AND status = '\(DeliveryStatus.succeeded.rawValue)' AND completedAt > ?",
      [host, now.addingTimeInterval(-DeliveryRequest.startGrace)])
    let sessions = try sessionStates(delivered.compactMap(\.target.ref))
    var watch = HostWatch(waitingForCue: Set(asking.filter { $0.waitsForCue(duty) }.map(\.sessionID)))
    for request in delivered {
      guard let id = request.target.ref, let session = sessions[id], session.hostID == host, !session.caughtUp(with: request, at: now) else { continue }
      watch.catchingUp.insert(id)
      expire(at: (request.completedAt ?? request.createdAt).addingTimeInterval(DeliveryRequest.startGrace))
    }
    return watch
  }

  private func rejudge(handedFromCue handed: Set<String>, caughtUp caught: Set<String>) throws {
    try write {
      let duty = try cueDuty()
      for id in handed.sorted() {
        guard let session = try sessionState(id), session.state == .known(.waitingForUser), !session.waitsForCue(duty) else { continue }
        try reopenForYou(id)
      }
      for id in handed.union(caught).sorted() { try settleSession(id) }
    }
  }
}
