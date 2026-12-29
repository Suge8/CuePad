import CloudKit
import Foundation

extension CloudSync {
  enum Outcome {
    case confirmed, retry, accountChange, paused
  }

  enum Trigger {
    case networkReturned, activated
  }

  @discardableResult
  func connectNow() async -> Bool {
    while let run = running {
      if let checking = run.checking {
        guard (try? await run.generation.outcome(of: Task<Bool, any Error> { await checking.value })) != nil else { return false }
        continue
      }
      if connected, run.gate.current != .lapsed { return true }
      switch run.account {
      case .waiting(.retry(let at, _)) where ContinuousClock.now >= at: startCheck(run.generation)
      case .waiting: return false
      case .idle, .checking: startCheck(run.generation)
      }
    }
    return false
  }

  /// `notified`：系统说账号变了才认的。
  func recheck(_ generation: SyncGeneration, notified: Bool = false) {
    let wasConnected = connected
    if notified { update(generation) { $0.notified = true } }
    guard let task = startCheck(generation) else { return }
    spawn(generation) {
      guard await task.value else { return }
      await self.pullAfterRecheck(wasConnected: wasConnected, generation)
    }
  }

  private func pullAfterRecheck(wasConnected: Bool, _ generation: SyncGeneration) {
    guard !generation.isOver, let puller = parts?.puller else { return }
    if wasConnected { spawn(generation) { await self.ensureAlertSubscriptions(generation) } }
    spawn(generation) { _ = try? await puller.pull() }
  }

  /// 回到前台（App 的唯一入口）：等着按退避再认的当场再认。iOS 上没登录、受限、停下等决定的也再认（换错的账号可能已换回来）；在认的那次是离开太久之前发出的也作废另认（答复是挂起前的账号，或一直不回），
  /// 回来之后才发出的（回前台那一声之后、变活跃之前别处用云起的）照常等它；
  /// 连着的认下的账号过期了（`AccountGate`，离开前台超过 `Foreground.lapse`）就当场认，不等头一次用云：
  /// App 被挂起期间换的账号，回来时补发的 `CKAccountChanged` 与别的活谁先谁后不定，不认就会把挂起前没传出去的传进新账号。
  /// 没过期的不认：那么短的时间里换不了账号，回前台少两个请求。
  public func activated() {
    guard let generation = running?.generation else { return }
    recheckIfWaiting(generation, for: .activated)
  }

  /// Mac 不接回前台的那两种：App Nap 的文档只说压低 CPU 与定时器、没说挂起 App，由此推断账号变化的通知在跑着时照常送到（未经真机验证）；
  /// 而 Mac 每次切回 App 都算激活，接了就是每次切换都关一次闸门、多两个请求。
  #if os(iOS)
  static let missesAccountChangesWhileInBackground = true
  #else
  static let missesAccountChangesWhileInBackground = false
  #endif

  func recheckIfWaiting(_ generation: SyncGeneration, for trigger: Trigger) {
    guard let run = running, run.generation === generation else { return }
    switch (run.account, trigger) {
    case (.waiting(.retry), _): recheck(generation)
    case (.idle, .activated) where run.gate.current == .lapsed: recheck(generation)
    case (.waiting(.accountChange), .activated), (.waiting(.paused), .activated):
      if Self.missesAccountChangesWhileInBackground { recheck(generation) }
    case (.checking, .activated) where run.gate.checkingSinceLapse: recheck(generation)
    case (.waiting(.accountChange), .networkReturned), (.waiting(.paused), .networkReturned), (.idle, _), (.checking, _): break
    }
  }

  /// 认下的账号过期了（`AccountGate.opens` 叫的）：连着、没在认就起一次认，认好由 `checkAccount` 叫被挡下的各路接着走。
  func recheckIfLapsed(_ generation: SyncGeneration) {
    guard let run = running, run.generation === generation, run.isConnected, run.checking == nil, run.gate.current == .lapsed else { return }
    startCheck(generation)
  }

  @discardableResult
  func startCheck(_ generation: SyncGeneration) -> Task<Bool, Never>? {
    update(generation) { run in
      switch run.account {
      case .checking(let task): task.cancel()
      case .waiting(.retry(_, let timer)): timer.cancel()
      case .idle, .waiting: break
      }
      let check = run.gate.begin(closing: run.isConnected), cloud = run.cloud
      let task = Task { await self.checkAccount(check, cloud, generation) }
      run.account = .checking(task)
      return task
    }
  }

  func isLatest(_ check: AccountGate.Check) -> Bool { running?.gate.admits(check) == true }

  func checkAccount(_ check: AccountGate.Check, _ cloud: any SyncCloud, _ generation: SyncGeneration) async -> Bool {
    let returned: Bool
    do {
      let status = try await withDeadline(RequestLimits.request, timing: coordinator.store.timing) { try await cloud.accountStatus() }
      await coordinator.accountStatus(status, from: check)
      switch status {
      case .available: break
      case .noAccount, .restricted: return await conclude(check, generation, .accountChange)
      default: return await conclude(check, generation, .retry)
      }
      let name = try await withDeadline(RequestLimits.request, timing: coordinator.store.timing) { try await cloud.accountName() }
      returned = await coordinator.account(name, from: check)
    } catch {
      guard isLatest(check) else { return false }
      if running?.backoff.isFresh == true { Self.log.notice("认 iCloud 账号失败，按退避再认：\(error.brief, privacy: .public)") }
      if !connected { await coordinator.accountFailed(error, from: check) }
      return await conclude(check, generation, .retry)
    }
    guard isLatest(check) else { return false }
    guard await !coordinator.stopped else {
      await conclude(check, generation, .paused)
      // 另起任务：停掉这一轮要等认账号的这次收尾，在这里等就是等自己
      if returned { Task { await self.startOver(generation) } }
      return false
    }
    if connected {
      guard await conclude(check, generation, .confirmed) else { return false }
      // 认的那阵闸门关着（`AccountGate.begin(closing:)`），被挡下的上传、文件与欠着的拉取照等待结束接着走
      coordinator.retryDue.yield(())
      return true
    }
    guard isLatest(check) else { return false }
    let parts = makeParts(cloud, generation)
    update(generation) { $0.link = .connected(parts) }
    await conclude(check, generation, .confirmed)
    await parts.sender.start()
    guard !generation.isOver else { return false }
    spawn(generation) {
      await parts.fileFetcher.start()
      await parts.fileSender.start()
    }
    update(generation) { $0.alertsAttemptedAt = .now }
    spawn(generation) { await self.ensureAlertSubscriptions(generation) }
    return true
  }

  @discardableResult
  private func conclude(_ check: AccountGate.Check, _ generation: SyncGeneration, _ outcome: Outcome) async -> Bool {
    var settled = false
    let concluded = update(generation) { run -> Bool in
      guard run.gate.end(check, verdict: run.isConnected ? (outcome == .confirmed ? .open : .unconfirmed) : nil, confirmed: outcome == .confirmed)
      else { return false }
      switch outcome {
      case .confirmed, .paused:
        if !run.backoff.isFresh { Self.log.notice("认好 iCloud 账号") }
        run.backoff.reset()
        run.account = outcome == .confirmed ? .idle : .waiting(.paused)
        if outcome == .confirmed { (settled, run.notified) = (run.notified, false) }
      case .accountChange:
        run.account = .waiting(.accountChange)
      case .retry:
        let at = ContinuousClock.now + run.backoff.next()
        let timer = Task {
          try? await Task.sleep(until: at, clock: .continuous)
          guard !Task.isCancelled else { return }
          self.recheck(generation)
        }
        run.account = .waiting(.retry(at: at, timer))
      }
      return true
    }
    guard concluded == true else { return false }
    accountChecks.yield(())
    if settled { await coordinator.accountSettled() }
    await coordinator.gateChanged()
    if outcome == .confirmed { transfers.resumed() } else { await parts?.fileFetcher.retry() }
    return outcome == .confirmed
  }

  public func relaySecret() async throws -> Data {
    try await usableCloud(for: .pull).relaySecret()
  }

  func usableCloud(for request: SyncCoordinator.Request) async throws -> any SyncCloud {
    let cloud = try await accountCloud()
    guard await coordinator.admits(request) else { throw RetryHeld() }
    return cloud
  }

  /// 账号闸门开着时的云：关着（在认、过期、停下等决定）就等到哪次认完开了；停了或被取消就抛。
  private func accountCloud() async throws -> any SyncCloud {
    let checks = accountChecks.stream()
    if !stopped, await !accountUsable() {
      for await _ in checks {
        if stopped { break }
        if await accountUsable() { break }
      }
    }
    try Task.checkCancellation()
    guard let cloud = running?.cloud else { throw CancellationError() }
    return cloud
  }

  /// 闸门开着、重试的时刻也到了时的云：按住时等放行，不跳过。
  private func admittedCloud(for request: SyncCoordinator.Request) async throws -> any SyncCloud {
    let due = coordinator.retryDue.stream()
    while true {
      let cloud = try await accountCloud()
      if await coordinator.admits(request) { return cloud }
      for await _ in due { break }
    }
  }

  private func accountUsable() async -> Bool { connected ? await coordinator.canSync : false }

  /// 订阅建在当前账号的私有库里：等账号闸门开着、重试的时刻也到了再对（`admittedCloud`），推送开关在对的那一刻读。
  /// 关着、按住时不跳过：那时改的开关就丢了（状态还是 `.active`，之后不会再对）；停下等决定的那段里等着的这次随这一代停掉，决定后新的一代连上时照最新的对。
  func ensureAlertSubscriptions(_ generation: SyncGeneration) async {
    guard Self.subscribesToAlerts, !generation.isOver else { return }
    update(generation) { $0.alertsAttemptedAt = .now }
    guard let cloud = try? await admittedCloud(for: .pull), !generation.isOver else { return }
    let status: AlertSubscriptionStatus
    do {
      let muted = try await coordinator.store.pushAlertsMuted()
      let failures = await AlertSubscriptions(zoneID: Self.zoneID).ensure(in: cloud, muted: muted)
      if let limited = failures.map({ SyncFault($0.error) }).filter(\.isWait).reduce(nil, SyncFault.merge) {
        await coordinator.hold(limited, waiting: false)
      }
      status = AlertSubscriptions.status(failures)
    } catch {
      status = .failed(error.diagnosis)
    }
    guard !generation.isOver else { return }
    await coordinator.setAlerts(status)
  }
}
