import Foundation

public enum Speech {
  public enum Trip: Equatable, Sendable {
    case sending
    case preparing(String)
    case sent
    case delivered
    case unconfirmed(String)
    case failed(Failure)

    public var failure: Failure? { if case .failed(let failure) = self { failure } else { nil } }

    public var unconfirmedReason: String? { if case .unconfirmed(let reason) = self { reason } else { nil } }

    /// 停在半路、不会自己往前走了
    public var stranded: Bool { failure != nil || unconfirmedReason != nil }

    public var awaitingResult: Bool {
      if case .preparing = self { return true }
      return inTransit
    }

    public var inTransit: Bool { self == .sending || self == .sent }
  }

  public enum Activity: Sendable { case pending, unconfirmed }

  public static func activity(_ request: DeliveryRequest, at moment: Moment) -> Activity? {
    guard request.status != .known(.preparing) else { return nil }
    if let due = lapse(request, at: moment), moment.now >= due { return .unconfirmed }
    switch trip(request, at: moment) {
    case .preparing, .failed: return nil
    case .sending, .sent: return .pending
    case .delivered, .unconfirmed: return .unconfirmed
    }
  }

  public enum Failure: Hashable, Sendable {
    case reported(String)
  }

  public static let unconfirmedReason = ShownText("送达尚未确认，可能已经执行，不会自动重发")

  public static let sendLimit: TimeInterval = 15

  public static let receiptLimit: TimeInterval = 60

  public static let cueWait: TimeInterval = 20

  public struct Moment: Equatable, Sendable {
    public var now: Date
    /// 从什么时候起本机写的传得出去；nil 是此刻传不出去
    public var reachableSince: Date?
    /// 收得到别的设备写的。和上一条是两件事：iCloud 空间满时传不出去，拉取照常
    public var hearsOthers: Bool
    public var localHost: String?
    /// Cue 值班的那台 Mac 说过再见（睡了、退出了，`MacPresence.saidGoodbye`）：对 Cue 说的话停在 iCloud 里等它
    public var asleep: String?

    public init(now: Date, reachableSince: Date?, hearsOthers: Bool, localHost: String? = nil) {
      self.now = now
      self.reachableSince = reachableSince
      self.hearsOthers = hearsOthers
      self.localHost = localHost
    }

    public static func always(at now: Date = .now, localHost: String? = nil) -> Moment {
      Moment(now: now, reachableSince: .distantPast, hearsOthers: true, localHost: localHost)
    }

    public func isLocal(_ host: String?) -> Bool { host != nil && host == localHost }

    /// 话说得过去、回执回得来（它睡没睡另说）
    public func reaches(_ host: String?) -> Bool { isLocal(host) || reachableSince != nil }

    /// 那台的近况收得到，库里它的样子算数
    public func hears(_ host: String?) -> Bool { isLocal(host) || hearsOthers }

    /// 从什么时候起说给那台的话它收得到、回执回得来；此刻不通或它睡着是 nil
    public func reachableSince(_ host: String?) -> Date? {
      if isLocal(host) { return .distantPast }
      return host != nil && host == asleep ? nil : reachableSince
    }

    /// 别处那台开没开着，库里记的算数
    public func seesPresence(of host: String) -> Bool { !isLocal(host) && hearsOthers }

    /// 知道别处的那台说过再见
    public func knowsAsleep(_ host: String) -> Bool { seesPresence(of: host) && host == asleep }
  }

  /// 对 Cue 说的：交到它手上之前一直在路上，值班的那台什么时候回来都会来取，没有说不准的时候。
  public static func trip(delivered: Date?, reachedServer: Bool, host: String?, at moment: Moment) -> Trip {
    if delivered != nil { return .delivered }
    return reachedServer && !moment.isLocal(host) ? .sent : .sending
  }

  public static func trip(_ request: DeliveryRequest, at moment: Moment) -> Trip {
    if awaitsDispatch(request) {
      if let expires = deadline(request, at: moment), moment.now >= expires { return .unconfirmed(unconfirmedReason.text) }
      if request.status == .known(.preparing) { return .preparing(ShownText("没有发送：\((request.reason ?? ShownText("等待会话就绪")).embedded)").text) }
      return request.reachedServer && !moment.isLocal(request.hostID) ? .sent : .sending
    }
    switch request.status.known {
    case .pending, .preparing, .executing, .confirming: return phase(request, at: moment)
    case .unconfirmed: return .unconfirmed(request.reason?.text ?? unconfirmedReason.text)
    case nil: return .unconfirmed(unconfirmedReason.text)
    case .succeeded: return .delivered
    case .failed: return .failed(.reported(request.failure ?? DeliveryRequest.unexplainedFailure))
    }
  }

  private static func awaitsDispatch(_ request: DeliveryRequest) -> Bool {
    request.status.known.map(DeliveryStatus.waiting.contains) == true
  }

  /// 到点没有结论就说没确认的时刻。对会话说的话没有：送没送到只听那台 Mac 的，它断线、重开之后会自己对账。作答与重试只在等 Mac 来取时没有；
  /// 开新会话的一直有，到点放开输入框，让他确认后另开。
  public static func deadline(_ request: DeliveryRequest) -> Date? {
    if request.mode == .known(.send), request.status != .known(.preparing) { return nil }
    return request.awaitsMac && request.mode != .known(.start) ? nil : lapse(request)
  }

  /// 过了这一刻还没结论，不再算在跑（岛、进行中的件数）。
  public static func lapse(_ request: DeliveryRequest) -> Date? {
    guard request.isOpen else { return nil }
    return awaitsDispatch(request) ? request.lateAt?.addingTimeInterval(receiptLimit) : request.deadlineAt
  }

  public static func lapse(_ request: DeliveryRequest, at moment: Moment) -> Date? {
    lapse(request).map { patient($0, host: request.hostID, at: moment) }
  }

  public static func deadline(_ request: DeliveryRequest, at moment: Moment) -> Date? {
    deadline(request).map { patient($0, host: request.hostID, at: moment) }
  }

  /// 刚连上、刚回到前台时，那边的结论可能早在 iCloud 里、只是还没拉到：先给一拉的时间，再说没确认。
  public static func patient(_ deadline: Date, host: String, at moment: Moment) -> Date {
    max(deadline, (moment.reachableSince(host) ?? .distantPast).addingTimeInterval(sendLimit))
  }

  public static func failedAt(_ request: DeliveryRequest, at moment: Moment) -> Date? {
    guard case .failed = trip(request, at: moment) else { return nil }
    return request.completedAt ?? request.modifiedAt
  }

  public static func undelivered(_ requests: [DeliveryRequest], at moment: Moment) -> Int {
    requests.count { request in
      guard request.mode == .known(.send) else { return false }
      return trip(request, at: moment).failure != nil
    }
  }

  private static func phase(_ request: DeliveryRequest, at moment: Moment) -> Trip {
    if let deadline = deadline(request, at: moment), moment.now >= deadline { return .unconfirmed(unconfirmedReason.text) }
    return moment.isLocal(request.hostID) ? .sending : .sent
  }
}
