import Foundation

extension CueStore {
  public func cueProfile() throws -> CueProfile? { try find(CueProfile.self, CueProfile.recordID) }

  @discardableResult
  public func updateCueProfile(_ edit: @Sendable (inout CueProfile) -> Void) throws -> CueProfile {
    try write { try editProfile(edit) }
  }

  public func enableCue(on host: String, moving: Bool) throws {
    try write {
      if let running = try cueProfile()?.activeHost, running != host, !moving {
        throw CueEnableError.runsElsewhere(try macAgents(on: running).shownName)
      }
      let usable = try macAgents(on: host)
      let available = AgentKind.allCases.filter(usable.brains.contains)
      guard let first = available.first else { throw CueEnableError.noRuntime(cue: try cueProfile()?.name ?? CueProfile.defaultName, why: usable.whyNoBrain) }
      _ = try editProfile { profile in
        profile.hostID = host
        profile.enabledAt = stamp
        if profile.runtime.known.map(available.contains) != true {
          profile.runtime = .known(first)
          profile.model = nil
          profile.fast = false
        }
      }
    }
  }

  func editProfile(_ edit: (inout CueProfile) -> Void) throws -> CueProfile {
    let stored = try cueProfile()
    var profile = stored ?? CueProfile()
    edit(&profile)
    if let stored, profile == stored { return stored }
    profile.modifiedAt = stamp
    try upsert(profile)
    return profile
  }

  public func cueState() throws -> CueState? { try find(CueState.self, CueState.recordID).map { try runtimeProjection($0) } }

  public func cueDuty() throws -> CueDuty {
    var duty = try cueAssignment()
    duty.host = try cueProfile()?.activeHost
    duty.shift = try duty.host.map { try cueState()?.state == .known(.error) ? .down : macOnline($0) ? .on : .asleep } ?? .off
    return duty
  }

  public func cueAssignment() throws -> CueDuty {
    let (tiers, stops, takenBack) = try chosen()
    return CueDuty(
      name: try cueProfile()?.name ?? CueProfile.defaultName, left: try cueState()?.left ?? [], asks: try cueAsks(), tiers: tiers, stops: stops, takenBack: takenBack, laters: try laters())
  }

  @discardableResult
  public func leaveToYou(_ sessionID: String) throws -> UUID {
    try write {
      guard let session = try sessionState(sessionID) else { throw CueStoreError.notFound }
      guard session.state.known?.isStopped == true else { throw CueStoreError.notStopped(session.title) }
      try leave(session)
      return CueState.recordID
    }
  }

  public func takeBack(_ sessionID: String) throws -> Bool {
    try write {
      let duty = try cueAssignment()
      guard let session = try sessionState(sessionID), duty.leftByCue(session) else { return false }
      let waits = duty.waiting(session).map { CueLeft.Wait(on: $0.on, seen: $0.seen, work: session.turnOpener?.delivery) }
      try putLeft(waits.map { [CueLeft(sessionID: sessionID, since: stamp, waits: $0)] } ?? [], removing: [sessionID])
      try putMark(.takenBack(sessionID), at: stamp)
      return true
    }
  }

  /// 这一停留给他看；它在等别的会话的照样等。`waiting` 为假是等到了、Cue 看过那个结果还没管，不再等：由他定。
  func leave(_ session: SessionState, waiting: Bool = true) throws {
    let waits = waiting ? try cueAssignment().waiting(session) : nil
    if try putLeft([CueLeft(sessionID: session.sessionID, since: session.stateSince, waits: waits)]) { try reopenLast(in: session.sessionID) }
  }

  /// 换上这几条会话的，拿掉 `removing` 的，两样都不再算数的一起清掉。交回变没变。
  @discardableResult
  func putLeft(_ given: [CueLeft], removing: [String] = []) throws -> Bool {
    let current = try cueState()
    let replaced = Set(given.map(\.sessionID) + removing)
    let others = current?.left.filter { !replaced.contains($0.sessionID) } ?? []
    let live = try select(SessionState.self, where: "sessionID IN (SELECT value FROM json_each(?))", [JSONColumn.encode(others.map(\.sessionID))])
    let left = others.filter { entry in live.contains { entry.holds(for: $0) || entry.waiting($0) != nil } } + given
    guard Set(left) != Set(current?.left ?? []) else { return false }
    let next = CueState(
      state: current?.state ?? .known(.settled), detail: current?.detail, fault: current?.fault, step: current?.step, round: current?.round, context: current?.context,
      left: left, modifiedAt: stamp)
    try upsert(next, updating: ["leftToYou", "modifiedAt"])
    return true
  }

  public func cueWaking() throws -> CueMessage? {
    guard let round = try cueState()?.round, let row = try find(CueMessage.self, round), row.wake != nil else { return nil }
    return row
  }

  public func setCueState(
    _ state: WorkState, detail: String? = nil, fault: Fault? = nil, step: CueActivity.Touch? = nil, round: UUID? = nil, context: CueContext? = nil,
    hostID: String? = nil, bootID: String? = nil
  ) throws {
    try write { try putCueState(state, detail: detail, fault: fault, step: step, round: round, context: context, hostID: hostID, bootID: bootID) }
  }

  func putCueState(
    _ state: WorkState, detail: String?, fault: Fault? = nil, step: CueActivity.Touch?, round: UUID?, context: CueContext?, hostID: String?, bootID: String?
  ) throws {
    let current = try cueState()
    let next = CueState(
      state: .known(state), detail: detail, fault: fault, step: step, round: round, context: context, left: current?.left ?? [], modifiedAt: stamp, hostID: hostID, bootID: bootID)
    if let current, (current.state, current.detail, current.step, current.round, current.context) == (next.state, next.detail, next.step, next.round, next.context),
      current.fault == next.fault,
      current.hostID == next.hostID, current.bootID == next.bootID {
      return
    }
    try upsert(next, updating: ["state", "detail", "fault", "step", "modifiedAt", "round", "context", "hostID", "bootID"])
  }
}
