import CloudKit
import CueStore
import Foundation
import os

/// 需要 App 带 iCloud（CloudKit）entitlement 与容器；没有 entitlement 的进程（命令行测试）不能调用 `start()`。
/// `start()` 认账号并开始上传，第一次拉由 App 发起（`syncNow`，它等得到拉完）；状态为 `.needsDecision` 时让用户选择后调用 `resolve(_:)`。
///
/// 冷启动：认过账号就能拉，第一拉不等别的；最低对端版本（`PeerFloor`）由发送者在第一次上传前对，拉取不等它（拉到的页里有门槛就当场看，`SyncCoordinator.meet`）。
///
/// 不用 CKSyncEngine：它的手动拉取只在收到过推送、知道哪个区有变化时才真的发请求（macOS 27.2 实测：全新状态的第一次之后，
/// 没收到推送就原地返回，有没有推送权限、限定区、带旧状态重启都一样），而 Mac 不收推送；它的待办队列又是库里推导的待推送之外的第二份事实。
/// 拉：令牌只有库里一份，什么时候拉由 App 定。
/// 推：库里推导的待推送是唯一队列，同一条记录同一时刻只在一批里。
public actor CloudSync {
  private static let containerIdentifier = AppIdentity.iCloudContainer
  static let zoneID = CKRecordZone.ID(zoneName: "CuePad", ownerName: CKCurrentUserDefaultName)
  let coordinator: SyncCoordinator
  /// 连上 iCloud（`SyncCloud`）：`start()` 里才连，没有 entitlement 的进程一建容器就崩。
  private let connect: @Sendable () -> any SyncCloud
  private let accountChanges: NotificationCenter
  private let foreground: Foreground
  enum Phase {
    case idle
    case running(Run)
    case resolving
    case stopped
  }
  var phase = Phase.idle
  let transfers = TransferBoard()
  private var stopping: Task<Void, Never>?
  private var startWaiters: [Promise<Bool>] = []
  let accountChecks = Broadcast<Void>(bufferingPolicy: .bufferingNewest(1))
  static let alertRetryInterval = Duration.seconds(60)
  static let log = Logger(subsystem: AppIdentity.id, category: "sync")

  #if os(iOS)
  static let subscribesToAlerts = true
  #else
  static let subscribesToAlerts = false
  #endif

  public init(store: CueStore) {
    self.init(store: store, foreground: .app) { CloudDatabase(container: CKContainer(identifier: Self.containerIdentifier), zoneID: Self.zoneID) }
  }

  /// `foreground` 默认一直在前台（测试）；App 用的是 `Foreground.app`。
  init(
    store: CueStore, accountChanges: NotificationCenter = .default, foreground: Foreground = Foreground(away: false),
    connect: @escaping @Sendable () -> any SyncCloud
  ) {
    coordinator = SyncCoordinator(store: store, zoneID: Self.zoneID)
    self.accountChanges = accountChanges
    self.foreground = foreground
    self.connect = connect
  }

  public nonisolated var stateUpdates: AsyncStream<SyncState> { coordinator.stateUpdates }

  public nonisolated var acceptedUpdates: AsyncStream<Void> { coordinator.acceptances.stream() }

  public nonisolated var fileTransfers: AsyncStream<[String: FileTransfer]> { transfers.stream }

  /// 等得起的（`waits`）连上之前也等着，等着时说得出在等什么（`fileTransfers`）；没在同步（没登录、停着）就抛 `notSyncing` 并记着，
  /// 再连上时划掉（`TransferBoard.resumed`），要的人看到了再要一次。
  public func fetchFile(_ key: String, _ urgency: FileUrgency, waits: Bool) async throws -> URL {
    let checks = accountChecks.stream()
    while await started() {
      if await connectNow(), let fileFetcher = parts?.fileFetcher {
        do { return try await fileFetcher.fetch(key, urgency, waits: waits) } catch FileFetchFailure.notSyncing { break }
      }
      guard waits, await !coordinator.halted else { break }
      transfers.set(key, await coordinator.unreachable ? .offline : .downloading(0))
      for await _ in checks { break }
      if Task.isCancelled { transfers.clear(key) }
    }
    try Task.checkCancellation()
    transfers.set(key, .failed(.notSyncing))
    throw FileFetchFailure.notSyncing
  }

  public nonisolated func retryFile(_ key: String) { if transfers.failure(key) != nil { transfers.clear(key) } }

  private func started() async -> Bool {
    switch phase {
    case .running: return true
    case .stopped, .resolving: return false
    case .idle: break
    }
    let waiter = Promise<Bool>()
    startWaiters.append(waiter)
    defer { startWaiters.removeAll { $0 === waiter } }
    return (try? await waiter.value()) ?? false
  }

  private func answerStartWaiters(_ started: Bool) { startWaiters.forEach { $0.resolve(.success(started)) } }

  var stopped: Bool {
    switch phase {
    case .stopped, .resolving: true
    case .idle, .running: false
    }
  }
  var running: Run? { if case .running(let run) = phase { run } else { nil } }
  var parts: Parts? { if case .connected(let parts) = running?.link { parts } else { nil } }
  var connected: Bool { parts != nil }

  @discardableResult
  func update<T>(_ generation: SyncGeneration, _ change: (inout Run) -> T) -> T? {
    guard case .running(var run) = phase, run.generation === generation else { return nil }
    let result = change(&run)
    phase = .running(run)
    return result
  }

  func makeParts(_ cloud: any SyncCloud, _ generation: SyncGeneration) -> Parts {
    let sender = RecordSender(uploader: cloud, coordinator: coordinator, generation: generation) { [coordinator] in
      try await PeerFloor(zoneID: Self.zoneID).settle(cloud, coordinator: coordinator)
      await coordinator.succeeded()
    }
    return Parts(
      puller: ZonePuller(source: cloud, coordinator: coordinator, generation: generation),
      sender: sender,
      fileSender: FileSender(cloud: cloud, coordinator: coordinator, board: transfers, generation: generation) { await sender.ready() },
      fileFetcher: FileFetcher(cloud: cloud, coordinator: coordinator, board: transfers, generation: generation)
    )
  }

  func spawn(_ generation: SyncGeneration, _ body: @escaping @Sendable () async -> Void) {
    guard !generation.isOver else { return }
    let id = UUID()
    let task = Task {
      await body()
      update(generation) { $0.background[id] = nil }
    }
    update(generation) { $0.background[id] = task }
  }

  public func start() async {
    let last = stopping
    await last?.value
    // 等的途中别处又停了一次：由那边决定
    guard stopping == last else { return }
    if case .running = phase { return }
    let generation = SyncGeneration()
    var run = Run(generation: generation, cloud: connect(), foreground: foreground)
    phase = .running(run)
    await coordinator.use(run.gate)
    await coordinator.loadToken()
    guard !generation.isOver else { return }
    let due = coordinator.retryDue.stream(), scanOwed = coordinator.scanOwed.stream(), network = NetworkReturns.stream()
    let accountChanged = accountChanges.notifications(named: .CKAccountChanged), lapses = run.gate.lapses, doubts = coordinator.accountDoubts.stream()
    run.watchers = [
      Task { [coordinator] in
        for await _ in network {
          await coordinator.connected()
          await self.parts?.puller.networkReturned()
          self.recheckIfWaiting(generation, for: .networkReturned)
        }
      },
      Task { for await _ in due { await self.parts?.puller.due() } },
      Task { for await _ in scanOwed { _ = try? await self.parts?.puller.pull() } },
      Task { [weak self] in
        for await _ in accountChanged { await self?.recheck(generation, notified: true) }
      },
      Task { [weak self] in
        for await _ in doubts { await self?.startCheck(generation) }
      },
      Task { [weak self] in
        for await _ in lapses { await self?.recheckIfLapsed(generation) }
      },
    ]
    if Self.subscribesToAlerts {
      // 手机或 iPad 改了推送开关（本机改的，或别的设备改了同步过来）：照新的对一遍订阅
      let muted = coordinator.store.observe { try $0.pushAlertsMuted() }
      run.watchers.append(Task { [weak self] in
        var first = true
        do {
          for try await _ in muted {
            if first { first = false; continue }
            await self?.realignAlerts(generation)
          }
        } catch {
          Self.log.error("推送开关的变化不再跟着改订阅：\(String(describing: error), privacy: .public)")
        }
      })
    }
    update(generation) { $0.watchers = run.watchers }
    answerStartWaiters(true)
    await connectNow()
  }

  public func stop() async { await stop(becoming: .stopped) }

  private func realignAlerts(_ generation: SyncGeneration) {
    guard running?.generation === generation, connected else { return }
    spawn(generation) { await self.ensureAlertSubscriptions(generation) }
  }

  /// 交回停完时是不是还归这一次：途中别处又停了一次（`stop`、`resolve`、`eraseEverything`）的，接下来由那边决定。
  @discardableResult
  private func stop(becoming next: Phase) async -> Bool {
    let run = running
    run?.generation.end()
    phase = next
    answerStartWaiters(false)
    accountChecks.yield(())
    let previous = stopping
    let teardown = Task {
      await previous?.value
      guard let run else { return }
      let checking = run.checking
      checking?.cancel()
      run.tasks.forEach { $0.cancel() }
      for task in run.tasks { await task.value }
      _ = await checking?.value
      guard case .connected(let parts) = run.link else { return }
      await parts.puller.stop()
      await parts.sender.stop()
      await parts.fileSender.stop()
      await parts.fileFetcher.stop()
    }
    stopping = teardown
    await teardown.value
    return stopping == teardown
  }

  @discardableResult
  public func syncNow() async throws -> SyncPullResult {
    guard await started() else {
      try Task.checkCancellation()
      return .incomplete
    }
    guard await connectNow(), let run = running, let parts else {
      try Task.checkCancellation()
      return .incomplete
    }
    let generation = run.generation
    // 只是补没建成的订阅：不能同步（停下等决定）或按住时不补，不然每过一阵就多一个等着的
    if Self.subscribesToAlerts, await coordinator.alertSubscription != .active, await coordinator.canSync, await coordinator.admits(.pull), !generation.isOver,
      running?.alertsAttemptedAt.map({ ContinuousClock.now - $0 >= Self.alertRetryInterval }) ?? true
    {
      update(generation) { $0.alertsAttemptedAt = .now }
      spawn(generation) { await self.ensureAlertSubscriptions(generation) }
    }
    await parts.sender.kick()
    return try await parts.puller.pull()
  }

  @discardableResult
  public func send(recordNames: Set<String>) async -> Bool {
    await renewIfLapsed()
    guard let sender = parts?.sender else { return false }
    return await sender.send(recordNames)
  }

  public func push() async {
    await renewIfLapsed()
    await parts?.sender.flush()
  }

  /// 认下的账号过期了（`AccountGate`）就先等认完再传：后台被叫醒后的头一次传（实时活动的推送地址、进后台前的收尾）不当场报没传成。
  /// 别的原因在认（账号变了的通知）照旧：传的当场 false，认好后照常重试。
  private func renewIfLapsed() async {
    if running?.gate.current == .lapsed { _ = await connectNow() }
  }

  public func resolve(_ resolution: SyncResolution) async throws {
    await stop(becoming: .resolving)
    do {
      try await coordinator.resolve(resolution)
    } catch {
      await restartAfterResolving()
      throw error
    }
    await restartAfterResolving()
  }

  /// 删除全部数据：先删 iCloud 里这个 App 的全部，再清空本机（`SyncCoordinator.erased`），之后照新装的样子接着同步、由对门槛那一处重建同步区。
  /// 只留门铃的密钥（`RelaySecret`）：一串随机数，不含你的内容。删了，还开着的那台随即又生成一把，换没换过去的两台各在各的房间，互相听不到。
  /// 断在哪由 `EraseInterrupted` 说。没走完就原样接着同步，再删一次从头走（删不在的不算错）。
  /// 先删区、再删订阅：订阅是整个账号的，先删它而区没删成，手机就收不到通知，Mac 又不建订阅、补不回来。
  /// 订阅也得删，不留给下次核对：同名的区重建之后，认着旧区的订阅还发不发通知没有核实过。
  /// 别的设备下次碰到同步区不在或换了（`SyncCoordinator.zoneMissing`）就停下等它的用户决定：跟着清空，或把它那份重新传上来。
  public func eraseEverything() async throws {
    await stop(becoming: .resolving)
    var reached = EraseInterrupted.Reached.nothing
    do {
      let cloud = connect()
      let mine = try await confirmAccount(cloud, is: coordinator.store.syncState(SyncCoordinator.accountKey))
      let zones = try await cloud.zones().filter { $0.zoneName != RelaySecret.zoneName }
      _ = try await confirmAccount(cloud, is: mine)
      reached = .cloudUnconfirmed
      try await cloud.deleteZones(zones)
      reached = .cloud
      for id in try await cloud.subscriptions().keys {
        _ = try await confirmAccount(cloud, is: mine)
        do { try await cloud.delete(id) } catch let error as CKError where error.code == .unknownItem {}
      }
      try await coordinator.erased()
    } catch {
      await restartAfterResolving()
      throw EraseInterrupted(reached: reached, underlying: error)
    }
    await restartAfterResolving()
  }

  /// 登回了原来的账号：换账号前后发出的请求可能落在另一个账号，答复晚到也不能记账，所以整轮停掉再重来，拉一次把停着时别处写的收回来。
  func startOver(_ generation: SyncGeneration) async {
    guard running?.generation === generation, await stop(becoming: .resolving) else { return }
    let mine = stopping
    await coordinator.returned()
    guard stopping == mine else { return }
    await restartAfterResolving()
    _ = try? await syncNow()
  }

  /// 现在登着的还是 `known` 那个账号才往下走，返回它；`known` 是 nil：这台还没记过账号，就认现在这个。换了的不是这台的，不删；接着同步时会认出来、停下等决定。
  /// 系统随时能换账号，所以每个会删东西的请求发出之前都核对一次。核对完到请求发出之间换的拦不住：CloudKit 的请求不能指定账号，总落在当时登着的那个上。
  private func confirmAccount(_ cloud: any SyncCloud, is known: Data?) async throws -> Data {
    let status = try await withDeadline(RequestLimits.request, timing: coordinator.store.timing) { try await cloud.accountStatus() }
    guard status == .available else { throw CKError(.notAuthenticated) }
    let name = Data(try await withDeadline(RequestLimits.request, timing: coordinator.store.timing) { try await cloud.accountName() }.utf8)
    guard known == nil || known == name else { throw CKError(.notAuthenticated) }
    return name
  }

  private func restartAfterResolving() async {
    guard case .resolving = phase else { return }
    await start()
  }
}
