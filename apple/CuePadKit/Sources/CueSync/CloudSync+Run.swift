import Foundation
import Synchronization
#if os(iOS)
import UIKit
#endif

extension CloudSync {
  struct Run: Sendable {
    let generation: SyncGeneration
    let cloud: any SyncCloud
    let gate: AccountGate
    var link = Link.unconfirmed
    var account = Account.idle
    /// 系统说账号变了，之后还没有一次认下账号
    var notified = false
    var backoff = Backoff()
    var watchers: [Task<Void, Never>] = []
    var background: [UUID: Task<Void, Never>] = [:]
    var alertsAttemptedAt: ContinuousClock.Instant?

    init(generation: SyncGeneration, cloud: any SyncCloud, foreground: Foreground) {
      self.generation = generation
      self.cloud = cloud
      gate = AccountGate(foreground: foreground)
    }

    var tasks: [Task<Void, Never>] {
      guard case .waiting(.retry(_, let timer)) = account else { return watchers + Array(background.values) }
      return watchers + Array(background.values) + [timer]
    }

    var isConnected: Bool { if case .connected = link { true } else { false } }

    var checking: Task<Bool, Never>? { if case .checking(let task) = account { task } else { nil } }
  }

  enum Link: Sendable {
    case unconfirmed
    case connected(Parts)
  }

  struct Parts: Sendable {
    let puller: ZonePuller
    let sender: RecordSender
    let fileSender: FileSender
    let fileFetcher: FileFetcher
  }

  enum Account: Sendable {
    case idle
    case checking(Task<Bool, Never>)
    case waiting(Wait)
  }

  enum Wait: Sendable {
    case retry(at: ContinuousClock.Instant, Task<Void, Never>)
    case accountChange
    case paused
  }
}

/// App 在不在前台。iOS 上离开前台后可能被挂起：挂起期间换了 iCloud 账号，回来时系统补发的通知（UIKit「Processing queued notifications」只保证排在触摸事件之前）
/// 与推送回调、接着跑的上传谁先谁后不定。所以离开前台超过 `lapse`，这之前认下的账号就不作数（`AccountGate`），要用云先再认一次。
/// `lapse` 取 30 秒：这条规则靠它短于在系统设置里退出一个 Apple 账号再登上另一个（要输密码、验证码）；后台被叫醒一次（推送给约 30 秒）认一次就够。
/// Mac 不挂起 App：一直算在前台（`app`）。
final class Foreground: Sendable {
  static let lapse = Duration.seconds(30)

  let now: @Sendable () -> ContinuousClock.Instant

  private struct State {
    var awaySince: ContinuousClock.Instant?
    /// 不在前台过 `lapse` 以上的那几段（已回到前台的）里最晚的「回来时刻 - lapse」：在它之前发出的认账号都不作数
    var staleBefore: ContinuousClock.Instant?
  }

  private let state: Mutex<State>

  init(away: Bool, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
    self.now = now
    state = Mutex(State(awaySince: away ? now() : nil))
  }

  func left() {
    let at = now()
    state.withLock { if $0.awaySince == nil { $0.awaySince = at } }
  }

  func returned() {
    let at = now()
    state.withLock { state in
      guard let since = state.awaySince else { return }
      state.awaySince = nil
      guard at - since >= Self.lapse else { return }
      state.staleBefore = max(state.staleBefore ?? at - Self.lapse, at - Self.lapse)
    }
  }

  /// 在 `since` 发出的那次认下的账号此刻还作不作数：那之后有一段不在前台的时间（从离开或从 `since` 起数，取晚的）到了 `lapse` 就不作数。
  func trusts(since: ContinuousClock.Instant) -> Bool {
    let at = now()
    return state.withLock { state in
      if let stale = state.staleBefore, since <= stale { return false }
      guard let away = state.awaySince else { return true }
      return at - max(away, since) < Self.lapse
    }
  }
}

extension Foreground {
  /// 这个 App 的，进程里只一份：iOS 上跟着进出前台，头一次用到要在 App 的代理里（`AppServices` 在代理里建）：冷启动到前台那次的 willEnterForeground 才收得到；
  /// 推送在后台拉起的冷启动没有这一声，从建起就算不在前台。资料库打不开、点重试时新建的 `AppServices` 沿用这份：在前台另建一份会一直算不在前台。
  /// 观察当场在发通知的线程上改，不排队：离开前台那一声不会落到挂起之后。
  static let app: Foreground = {
    #if os(iOS)
    let foreground = Foreground(away: true)
    let center = NotificationCenter.default
    _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in foreground.left() }
    _ = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { _ in foreground.returned() }
    return foreground
    #else
    Foreground(away: false)
    #endif
  }()
}

/// 账号闸门：同步的各路（拉、传、文件、门铃密钥）用云之前都问它（`SyncCoordinator.canSync`）。认账号时关上，认下了才开；
/// 开着而认下它之后离开前台太久（`Foreground.trusts`）算过期（`lapsed`），问到的那一路叫一声（`lapses`），由同步起一次认（`CloudSync.recheckIfLapsed`）；
/// 回到前台时过期了也当场认（`CloudSync.activated`）。「挂起期间换了账号要先认出来」只在这里定。
final class AccountGate: Sendable {
  struct Check: Sendable {
    fileprivate let gate: AccountGate
    fileprivate let seq: Int
    /// 发出的时刻（`Foreground.now`）：认下的账号从这一刻起作数，不从答复到的那刻起（答复可能是挂起前问到的）
    fileprivate let began: ContinuousClock.Instant
  }

  enum Verdict: Sendable {
    case open
    case checking
    case unconfirmed
    case lapsed
  }

  private struct State {
    var verdict = Verdict.open
    var issued = 0
    /// 在认的那次（最新发出、还没认完的）是第几次、什么时候发出
    var latest: (seq: Int, began: ContinuousClock.Instant)?
    /// 认下当前账号的那次认在什么时刻发出；还没认下过是 nil（那时还没连上，各路本就不用云）
    var confirmedAt: ContinuousClock.Instant?
    /// 过期之后起的认还没认完：这期间仍算过期，等它的（`CloudSync.renewIfLapsed`）照样等
    var renewing = false

    func current(_ foreground: Foreground) -> Verdict {
      if renewing { return .lapsed }
      guard verdict == .open, let at = confirmedAt, !foreground.trusts(since: at) else { return verdict }
      return .lapsed
    }
  }

  private let state = Mutex(State())
  private let foreground: Foreground
  let lapses: AsyncStream<Void>
  private let lapsed: AsyncStream<Void>.Continuation

  init(foreground: Foreground = Foreground(away: false)) {
    self.foreground = foreground
    (lapses, lapsed) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
  }

  var current: Verdict { state.withLock { $0.current(foreground) } }

  /// 要用云时问：开着才放行；过期了叫一声（`lapses`），认好之前都不放行。
  func opens() -> Bool {
    let verdict = current
    if verdict == .lapsed { lapsed.yield() }
    return verdict == .open
  }

  func begin(closing: Bool) -> Check {
    let began = foreground.now()
    return state.withLock { state in
      state.issued += 1
      state.latest = (state.issued, began)
      if closing, state.current(foreground) == .lapsed { state.renewing = true }
      if closing, state.verdict == .open { state.verdict = .checking }
      return Check(gate: self, seq: state.issued, began: began)
    }
  }

  func admits(_ check: Check) -> Bool { check.gate === self && state.withLock { $0.latest?.seq == check.seq } }

  /// 在认的那次是离开前台太久之前发出的（`Foreground.trusts`）：答复是挂起前的账号，或一直不回。回来之后才发出的照常等它。
  var checkingSinceLapse: Bool {
    state.withLock { state in state.latest.map { !foreground.trusts(since: $0.began) } ?? false }
  }

  /// `confirmed`：这次认下了账号（还是原来那个、能同步），从它发出的时刻起作数。
  func end(_ check: Check, verdict: Verdict?, confirmed: Bool) -> Bool {
    guard check.gate === self else { return false }
    return state.withLock { state in
      guard state.latest?.seq == check.seq else { return false }
      state.latest = nil
      state.renewing = false
      if let verdict { state.verdict = verdict }
      if confirmed { state.confirmedAt = check.began }
      return true
    }
  }
}
