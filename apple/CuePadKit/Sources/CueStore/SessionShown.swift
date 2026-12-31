import Foundation

/// 一个会话此刻显示成什么：看板的卡、会话条、侧栏、会话页、Cue 的摘要、小组件与灵动岛、通知、手机都读这一个推导，界面只把它映成字、色、图标。
///
/// 输入分两半，手机只有前一半，走同一个函数：
/// - 落盘的事实：会话那一行（`SessionState`：状态、时刻、出错原因、问题）、那台 Mac 的在线记录（`runtimeUntil`、`offlineMac`，
///   由 `CueStore.runtimeProjection` 盖上）、发给它的话（`SessionTalk`）、这台设备的已读记号（`SessionMarks`）、Cue 的值班（`CueDuty`）。
/// - 这台 Mac 上活着的进程：此刻在不在出字（`speaking`，桥上才有）。看板与会话页摆的那一行在 Mac 上先盖了桥上的那份（`withHostedState`），
///   状态的转换是立即落盘的，两边只差在节流的进展细节上。
///
/// 转移（状态列 `WorkState` 由 Agent 报、`StateRecorder` 写）：
/// - 开工：thinking/tool/delegating/reviewing/compacting → `.working`；在等你答 → `.asking`，Cue 值班且这题归它 → `.cueAsking`
/// - 做完：settled → 留给你的（`awaitsReply`）`.awaitsReply`，问了 Cue 在等回话 `.cueAsking`，在等别的会话的、Cue 值班其余的 `.resting`，没读过 `.unread`，读过 `.idle`，还没说过话 `.fresh`
/// - 出错：error → 断在源头的（登录、额度、繁忙、没网，`Fault`）`.halted`，别的 `.failed`；进程中途死了：interrupted → `.interrupted`；会话收起：ended → `.ended`
/// - 那台 Mac 的在线记录过期或换了开机：状态不再可信（`runtimeState` 读成未确认）→ `.unknown`；
///   同一次开机的那台再报到、或桥再认回这个进程 → 回到它报的状态。停下来等他的（`asksYou`、`awaitsReply`）不变：睡着的 Mac 上它不会自己走开，
///   照停下时的样子写
/// - 话此刻送不到它的 Mac：另记在 `away` 上，不占状态
/// - 有一句话在路上或没送到：`.delivery` 盖在上面（Agent 已在忙时只带一句 `transit`）；没送到的那句看过之前一直盖着，后来又说的话送到了也不换成已送达；
///   最后一句没送到、它停在原处的，看过也还盖着，到他重发、划掉或另说一句为止。停着时盖着它就是在等你（`stranded`）
public struct SessionShown: Hashable, Sendable {
  public enum Status: Hashable, Sendable {
    case delivery(DeliveryShown)
    case working(WorkState)
    case asking
    case awaitsReply
    case cueAsking
    case failed(Fault.Kind)
    /// 断在源头，等它接回来（`Outage`）；进行中的样子，只是停着
    case halted(Fault, needsYou: Bool)
    case unread
    case idle
    case resting
    case fresh
    case ended
    case interrupted
    case unknown
  }

  public let status: Status
  public var transit: DeliveryShown.Transit?
  public var clock: SessionClock?
  public var cue: String?
  public var speaking: Bool
  /// 停着，最近一轮一句话也没说（刚开工就被叫停）：没有新回复可写。
  public var silent: Bool
  /// 话此刻送不到它的 Mac：离线，或关了手机遥控。界面据此褪掉状态的颜色与动（`still`），只在这里推
  public private(set) var away: MacAway?

  public init(status: Status, transit: DeliveryShown.Transit? = nil, clock: SessionClock? = nil, cue: String? = nil, speaking: Bool = false, silent: Bool = false) {
    self.status = status
    self.transit = transit
    self.clock = clock
    self.cue = cue
    self.speaking = speaking
    self.silent = silent
  }

  public var agentBusy: Bool {
    switch status {
    case .delivery(.preparing): false
    case .working, .asking, .delivery: true
    case .unknown: away == nil
    default: false
    }
  }
}

/// 推一个会话显示成什么要看的、发给它的话：最近一句（在路上、送到了没有），与最近一句没送到的（看过之前盖在状态上）。
/// 没送到的那句只在这里认：列表、看板、搜索、排序、会话页都从这里拿，不各认各的。
public struct SessionTalk: Sendable, Equatable {
  public let latest: DeliveryRequest?
  public let failed: DeliveryRequest?

  public static let none = SessionTalk(latest: nil, among: [])

  /// among：发给这个会话的话里可能没送到的那些（`SessionListItem.unsettled`，或会话页上的全部）。
  public init(latest: DeliveryRequest?, among requests: [DeliveryRequest]) {
    self.latest = latest
    failed = requests.filter { $0.mode == .known(.send) && $0.status == .known(.failed) }.max { $0.createdAt < $1.createdAt }
  }
}

extension SessionListItem {
  public var talk: SessionTalk { SessionTalk(latest: delivery, among: unsettled) }
}

extension SessionShown {
  public init(
    _ session: SessionState, talk: SessionTalk = .none, marks: SessionMarks? = nil, cue duty: CueDuty, speaking: Bool = false,
    at moment: Speech.Moment
  ) {
    let delivery = talk.latest, seen = session.stranded == nil ? marks?.seen : nil
    let cue = duty.name
    let yours = session.waitsForYou(duty), state = yours ? session.state : session.runtimeState
    let own = SessionClock.reading(state, stateSince: session.waitsSince, busySince: session.busySince)
    let busy = state.isWorking || state == .known(.waitingForUser)
    let reported = session.leaving && state == .known(.waitingForUser) ? .idle : Self.status(of: state, fault: session.fault, since: session.stateSince)
    let asked = state.known != nil && session.waitsForCue(duty) ? Status.cueAsking : reported
    let unseenFailure = DeliveryShown.phase(of: talk.failed, for: session, seen: seen, at: moment).flatMap { if case .failed = $0 { $0 } else { nil } }
    switch unseenFailure ?? DeliveryShown.phase(of: delivery, for: session, seen: seen, at: moment) {
    case .failed(let failure):
      self.init(status: .delivery(.failed(failure)), clock: own, cue: cue, speaking: speaking)
    case let phase? where busy:
      let transit = if case .inTransit(let transit) = phase { transit } else { nil as DeliveryShown.Transit? }
      self.init(status: asked, transit: transit, clock: own, cue: cue, speaking: speaking)
    case let phase?:
      let clock = delivery.map { phase == .inTransit(.unconfirmed) ? SessionClock.ago($0.createdAt) : .sent(since: $0.createdAt) }
      self.init(status: .delivery(phase), clock: clock, cue: cue, speaking: speaking)
    case nil where state == .known(.settled):
      let unread = session.isUnread(marks, at: moment.now), wait = duty.wait(of: session)
      let rest: Status = session.awaitsReply(duty) ? .awaitsReply : wait.map { $0 == .cue ? .cueAsking : .resting } ?? (duty.shift == .on ? .resting : unread ? .unread : .idle)
      self.init(status: session.hasStarted ? rest : .fresh, clock: own, cue: cue, speaking: speaking, silent: session.saidNothing)
    case nil:
      self.init(status: asked, clock: own, cue: cue, speaking: speaking)
    }
    away = session.away(at: moment)
  }

  /// 不看送达、已读与那台 Mac 在不在线时的样子（通知、排序）。
  public init(_ session: SessionState, cue: CueDuty) {
    self.init(session, cue: cue, at: .always())
  }

  /// 会话还没开出来，照开它的那条请求写（`CueBoardItem.launch`）。没开成的是 nil：那件任务已回到待办。
  public init?(opening launch: DeliveryRequest, at moment: Speech.Moment) {
    let trip = Speech.trip(launch, at: moment)
    let phase: DeliveryShown
    switch trip {
    case .failed: return nil
    case .preparing(let reason): phase = .preparing(reason)
    case .unconfirmed: phase = .inTransit(.unconfirmed)
    // 那台 Mac 已经领去开了，或开好了、会话那一行还没到
    case .sending, .sent, .delivered: phase = .inTransit(launch.isWithdrawable ? .sending : .waking)
    }
    self.init(status: .delivery(phase), clock: .sent(since: launch.createdAt))
  }

  /// 只有一个状态值时（子代理、锁屏通知读到的那一行）。
  public init(state: Open<WorkState>, fault: Fault? = nil) { self.init(status: Self.status(of: state, fault: fault)) }

  private static func status(of state: Open<WorkState>, fault: Fault?, since: Date = .distantPast) -> Status {
    switch state.known {
    case .thinking, .tool, .delegating, .reviewing, .compacting: .working(state.known!)
    case .waitingForUser: .asking
    case .error: fault.map { $0.kind.isShared ? .halted($0, needsYou: $0.needsYou(since: since)) : .failed($0.kind) } ?? .failed(.other)
    case .settled: .idle
    case .ended: .ended
    case .interrupted: .interrupted
    case nil: .unknown
    }
  }
}

/// 话此刻送不到的那台 Mac：离线（`CueStore.offMacs`），或关了手机遥控。写好的都先留在这台设备上。
public struct MacAway: Hashable, Sendable {
  public let mac: String
  public let remoteOff: Bool

  public init(mac: String, remoteOff: Bool) { (self.mac, self.remoteOff) = (mac, remoteOff) }
}

extension SessionState {
  /// 那台 Mac 的在线记录还担保着这一行报的状态：同一次开机、还在线（`runtimeUntil`）；已收起、被打断的不靠进程，一直可信。
  public var runtimeConfirmed: Bool { runtimeUntil != nil || state == .known(.ended) || state == .known(.interrupted) }

  public var runtimeState: Open<WorkState> { runtimeConfirmed ? state : .unknown("unconfirmed") }

  /// 话此刻送不到它所在的 Mac 的话，是哪台、为什么。
  public func away(at moment: Speech.Moment) -> MacAway? {
    if !moment.isLocal(hostID), let remoteOffMac { return MacAway(mac: remoteOffMac, remoteOff: true) }
    return moment.seesPresence(of: hostID) ? offlineMac.map { MacAway(mac: $0, remoteOff: false) } : nil
  }

  /// 停下来问的这一句在等 Cue 答（`CueDuty.answers`）。
  public func waitsForCue(_ cue: CueDuty) -> Bool { answerableQuestion != nil && cue.answers(self) }

  /// 停下来问你：不等 Cue 答的都是问你，事已收尾、它要走了的不算（`leaving`）。只看它停在哪、归谁，不看它的 Mac 在不在：
  /// 睡着了还是你的事，等它上线才答得出去（`away`）。
  public func asksYou(_ cue: CueDuty) -> Bool { state == .known(.waitingForUser) && !leaving && !waitsForCue(cue) }

  /// 停下来留给你的（歇下的、出错的、被打断的）。同样不看它的 Mac 在不在。
  public func awaitsReply(_ cue: CueDuty) -> Bool { state.known.map(Self.leftStops.contains) == true && !leaving && cue.leftToYou(self) }

  /// 停在这一刻等着他：问他的，留给他回的，他的话没送到、停在原处的。
  public func waitsForYou(_ cue: CueDuty) -> Bool { asksYou(cue) || awaitsReply(cue) || stranded != nil }

  /// 它的 Mac 没了音信之后的样子（在线记录到期）：灵动岛按它算到点变成什么，和到点重读是同一个推导。
  public var lapsed: SessionState {
    var session = self
    session.runtimeUntil = nil
    return session
  }

  /// 送到了的话（与斜杠命令）什么时候算了结，只有这一处：会话在干活、送到之后状态变过、这句话写下之后答过一轮、
  /// 这句话开的那一轮已经开始了（送达记在这一轮跑完之后也算：OpenCode 的模板命令、Claude Code 等一轮做完才确认收下）、
  /// 它答的那一问已经不在问了（几问排着时答完一问接着就是下一问，状态不变）；
  /// 斜杠命令另有送到之后过了 `DeliveryRequest.startGrace` 还没动静（不开新一轮的命令，如 /name）。说的话一定开一轮，不按时间猜：
  /// Agent 在送到与开工之间死掉，记成被打断（`CueStore.holdsTurn`），同样算了结；送达可能记在它死掉之后，所以会话停掉时只看这句话是不是在那之前写的。
  /// 没了结的算"刚送到、还没开工"：界面上标送达（只有说的话、回答与重试标，不看时间），会话算在用、不休眠（`CueStore.talking`），
  /// 命令的宽限由宿主到期再判（`followHostedSessions`）。
  public func caughtUp(with request: DeliveryRequest, at now: Date) -> Bool {
    let delivered = request.completedAt ?? request.createdAt
    let closed = state.known.map(WorkState.closed.contains) == true
    return runtimeState.isWorking || stateSince > delivered || (closed && stateSince > request.createdAt) || ran(request)
      || request.answer.map { $0.promptID != question?.promptID } == true
      || (request.mode == .known(.command) && now >= delivered.addingTimeInterval(DeliveryRequest.startGrace))
  }

  /// 交给它了，还没读：Cue 说的并进别人开的那一轮（`SendPolicy.cue`），做完手上这一步才读。他自己说的一到就开新一轮，不排
  public func queues(_ request: DeliveryRequest) -> Bool {
    request.isFromCue && [.known(.confirming), .known(.succeeded)].contains(request.status) && runtimeState.isWorking && turnOpener?.delivery != request.id
  }

  /// 这句话写下之后答过一轮，或它开的那一轮已经开始了。
  func ran(_ request: DeliveryRequest) -> Bool {
    answered(since: request.createdAt) || (turnOpener?.delivery == request.id && (turnStartedAt ?? .distantPast) > request.createdAt)
  }

  public func isWaking(by delivery: DeliveryRequest?, at moment: Speech.Moment) -> Bool {
    DeliveryShown.phase(of: delivery, for: self, at: moment) == .inTransit(.waking)
  }

  public func staysEnded(by delivery: DeliveryRequest?, at moment: Speech.Moment) -> Bool {
    state == .known(.ended) && !isWaking(by: delivery, at: moment)
  }
}

public enum DeliveryShown: Hashable, Sendable {
  case preparing(String)
  case inTransit(Transit)
  case failed(Speech.Failure)

  public enum Transit: Hashable, Sendable {
    case sending
    case waking
    case unconfirmed
  }

  public static func phase(of request: DeliveryRequest?, for session: SessionState, seen: Date? = nil, at moment: Speech.Moment) -> DeliveryShown? {
    guard let request, let mode = request.mode.known, DeliveryMode.toSession.contains(mode) else { return nil }
    let trip = Speech.trip(request, at: moment)
    switch trip {
    case .preparing(let reason): return .preparing(reason)
    case .unconfirmed: return mode == .retry ? nil : .inTransit(.unconfirmed)
    case .sending, .sent:
      if session.runtimeState.isWorking && session.stateSince > request.createdAt { return nil }
      return .inTransit(session.state == .known(.ended) ? .waking : .sending)
    // 送到了，会话还没动：同水滴一样仍算在路上（`SpeechStage`）
    case .delivered:
      return session.caughtUp(with: request, at: moment.now) ? nil : .inTransit(session.state == .known(.ended) ? .waking : .sending)
    case .failed(let failure):
      return (seen ?? .distantPast) > (Speech.failedAt(request, at: moment) ?? moment.now) ? nil : .failed(failure)
    }
  }
}

/// 状态旁那个时钟读的是哪一刻；怎么写成字在界面层。
public enum SessionClock: Hashable, Sendable, Codable {
  case running(since: Date)
  case waiting(since: Date)
  case sent(since: Date)
  case ago(Date)

  public static func reading(_ state: Open<WorkState>, stateSince: Date, busySince: Date?) -> SessionClock? {
    if state == .known(.waitingForUser) { return .waiting(since: stateSince) }
    if state.isWorking { return busySince.map(SessionClock.running(since:)) }
    return .ago(stateSince)
  }

  public var since: Date {
    switch self {
    case .running(let since), .waiting(let since), .sent(let since), .ago(let since): since
    }
  }
}
