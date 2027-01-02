import CloudKit
import CueStore
import Foundation

/// 多急着要这份文件。
public enum FileUrgency: Int, Comparable, Sendable {
  /// 在屏上，或快滚到了
  case visible
  /// 点开了、Agent 要读、导出要写
  case needed

  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// 取文件的唯一一处：谁要、先取哪份、在这种网络上取不取、断了怎么接着，都在这里定；取得怎样写在 `TransferBoard`。
///
/// 要文件就是调 `fetch`，等到它在本机才返回；不要了就取消。要得急的在前，一样急的后来的在前（刚滚到的那张先取）。
/// 同步停了再起（`stop`、`start`）还是这一份：没连上、没登录、换账号、连不上、限流，要的人都一直等着，好了接着取；只有再试也没用的（坏了、没了、被拒）才抛给他。
actor FileFetcher {
  static let parallel = 4
  /// 没点开就自动取的，一份最多这么大；再大的先画小图，点开才取。
  static let unaskedLimit = 20_000_000
  static let cacheLimit = 500_000_000

  /// Mac 不管有没有人在看，在后台把文件收全：Agent 按路径读得到。手机与 iPad 只取要看的，本机最多留 `cacheLimit`。
  #if os(macOS)
  static let keepsEverything = true
  #else
  static let keepsEverything = false
  #endif

  private struct Want {
    let urgency: FileUrgency
    let waits: Bool
    let turn: Int
    let answer: Promise<URL>
  }

  private let coordinator: SyncCoordinator
  private let board: TransferBoard
  /// 连着的云；没连上、停着是 nil
  private var cloud: (any FileCloud)?
  /// 停了，不会再起
  private var over = false
  private var files: AttachmentFiles { coordinator.store.files }
  private var wants: [String: [UUID: Want]] = [:]
  /// Mac 还没收下的，后到的先取
  private var missing: [String] = []
  private var seen: Set<UUID> = []
  private var running: [String: (attachment: Attachment, task: Task<Void, Never>)] = [:]
  /// 这一趟没取成的，等重试的时刻或网络变了再试
  private var parked: Set<String> = []
  private var turns = 0
  private var untrimmed = 0
  private var pumping = false
  private var pumpAgain = false
  private var tasks: [Task<Void, Never>] = []

  init(coordinator: SyncCoordinator, board: TransferBoard) {
    self.coordinator = coordinator
    self.board = board
  }

  func start(_ cloud: any FileCloud) async {
    self.cloud = cloud
    let arrivals = coordinator.store.observe { try $0.latestAttachment() }
    let network = NetworkReturns.online(), due = coordinator.retryDue.stream()
    tasks.forEach { $0.cancel() }
    tasks = [
      Task {
        do { for try await _ in arrivals { await self.recordsChanged() } } catch where !Task.isCancelled { await self.coordinator.failed(error) } catch {}
      },
      Task { for await _ in network { self.retry() } },
      Task { for await _ in due { self.retry() } },
    ]
    retry()
    if !Self.keepsEverything { await trim() }
  }

  /// `final`：不会再起，等着的、之后来的都当场得到答案。
  func stop(final: Bool) {
    cloud = nil
    over = final
    tasks.forEach { $0.cancel() }
    tasks = []
    running.values.forEach { $0.task.cancel() }
    if final { wants.keys.forEach { answer($0, .failure(NotSyncing())) } } else { pump() }
  }

  func fetch(_ key: String, _ urgency: FileUrgency = .needed, waits: Bool = true) async throws -> URL {
    if let url = files.fileURL(for: key) { return url }
    guard !over else { throw NotSyncing() }
    if urgency == .needed { parked.remove(key) } else if let failure = board.failure(key) { throw failure }
    let id = UUID(), answer = Promise<URL>()
    turns += 1
    wants[key, default: [:]][id] = Want(urgency: urgency, waits: waits, turn: turns, answer: answer)
    defer { drop(key, id) }
    pump()
    return try await answer.value()
  }

  /// 没人要了：在取的那份，这种网络上本来就会自动取的接着取完，其余停下。
  private func drop(_ key: String, _ id: UUID) {
    wants[key]?[id] = nil
    guard wants[key]?.isEmpty == true else { return }
    wants[key] = nil
    guard let running = running[key] else {
      if board.failure(key) == nil { board.clear(key) }
      return
    }
    if !Self.allows(running.attachment, .visible) { running.task.cancel() }
  }

  /// 省流量模式只取点开的；蜂窝与热点上视频也等点开；太大的都等点开。
  private static func allows(_ attachment: Attachment, _ urgency: FileUrgency) -> Bool {
    if keepsEverything || urgency == .needed { return true }
    return switch NetworkReturns.cost {
    case .free: attachment.byteCount <= unaskedLimit
    case .metered: attachment.byteCount <= unaskedLimit && PreviewKind(fileName: attachment.key) != .video
    case .constrained: false
    }
  }

  private func recordsChanged() async {
    if Self.keepsEverything {
      do {
        for attachment in try await coordinator.store.attachments() where seen.insert(attachment.id).inserted && files.fileURL(for: attachment.key) == nil {
          missing.append(attachment.key)
        }
      } catch {
        await coordinator.failed(error)
      }
    }
    pump()
  }

  func retry() {
    parked = []
    pump()
  }

  private func pump() {
    pumpAgain = true
    guard !pumping else { return }
    pumping = true
    Task {
      while pumpAgain {
        pumpAgain = false
        await fill()
      }
      pumping = false
    }
  }

  private func fill() async {
    let usable = await coordinator.canSync, calm = await coordinator.admits(.fileDownload(urgent: false)), urgent = await coordinator.admits(.fileDownload(urgent: true))
    let queue = wants.compactMap { key, asked in asked.values.map { ($0.urgency, $0.turn) }.max { $0 < $1 }.map { (key: key, urgency: $0.0, turn: $0.1) } }
      .sorted { ($0.urgency, $0.turn) > ($1.urgency, $1.turn) }
    for (key, urgency, _) in queue where running[key] == nil {
      if let url = files.fileURL(for: key) {
        answer(key, .success(url))
        continue
      }
      let attachment: Attachment?, cleaned: Bool
      do {
        attachment = try await coordinator.store.attachment(key)
        cleaned = attachment == nil ? try await isCleaned(key) : false
      } catch {
        await coordinator.failed(error)
        refuse(key, error)
        continue
      }
      guard wants[key] != nil, running[key] == nil else { continue }
      if cleaned {
        board.set(key, .failed(.cleaned))
        answer(key, .failure(FileFetchFailure.cleaned))
        continue
      }
      if let attachment, !Self.allows(attachment, urgency) {
        board.clear(key)
        continue
      }
      guard let cloud, usable else {
        hold(key, NotSyncing())
        continue
      }
      guard let attachment else {
        hold(key, CueStoreError.notFound)
        continue
      }
      guard !parked.contains(key), urgency == .needed ? urgent : calm else {
        hold(key, RetryHeld())
        continue
      }
      if urgency == .needed || running.count < Self.parallel { begin(attachment, cloud) } else { board.set(key, .waiting) }
    }
    while let cloud, usable, calm, running.count < Self.parallel, let key = missing.last(where: { running[$0] == nil && !parked.contains($0) }) {
      guard files.fileURL(for: key) == nil, let attachment = try? await coordinator.store.attachment(key) else {
        missing.removeAll { $0 == key }
        continue
      }
      if running[key] == nil { begin(attachment, cloud) }
    }
  }

  /// 还没跟云端对过一遍的，记录可能只是没到。
  private func isCleaned(_ key: String) async throws -> Bool {
    if await !coordinator.facts.reconciled, try await coordinator.store.hasSynced() { return false }
    return try await coordinator.store.isCleanedAttachment(key)
  }

  private func hold(_ key: String, _ reason: any Error) {
    board.set(key, .waiting)
    refuse(key, reason)
  }

  /// 此刻取不了：等不起的当场得到原因，等得起的接着等。
  private func refuse(_ key: String, _ error: any Error) {
    for want in (wants[key] ?? [:]).values where !want.waits { want.answer.resolve(.failure(error)) }
  }

  private func begin(_ attachment: Attachment, _ cloud: any FileCloud) {
    let key = attachment.key
    board.set(key, .downloading(0))
    running[key] = (attachment, Task {
      let result: Result<URL, any Error>
      do { result = .success(try await download(attachment, from: cloud)) } catch { result = .failure(error) }
      await ended(key, result)
    })
  }

  private func ended(_ key: String, _ result: Result<URL, any Error>) async {
    let cancelled = running[key]?.task.isCancelled == true, bytes = running[key]?.attachment.byteCount ?? 0
    running[key] = nil
    switch result {
    case .success(let url):
      board.clear(key)
      answer(key, .success(url))
      missing.removeAll { $0 == key }
      untrimmed += bytes
      if !Self.keepsEverything, untrimmed > Self.cacheLimit / 10 { await trim() }
    case .failure(let failure as FileFetchFailure):
      board.set(key, .failed(failure))
      answer(key, .failure(failure))
      missing.removeAll { $0 == key }
    case .failure(let error):
      if !cancelled {
        parked.insert(key)
        await coordinator.hold(await coordinator.failed(error), waiting: false)
        refuse(key, error)
      }
      if wants[key] == nil { board.clear(key) }
    }
    pump()
  }

  private func answer(_ key: String, _ result: Result<URL, any Error>) {
    for want in (wants[key] ?? [:]).values { want.answer.resolve(result) }
  }

  private func download(_ attachment: Attachment, from cloud: any FileCloud) async throws -> URL {
    let board = board, key = attachment.key, name = attachment.id.uuidString.lowercased()
    let record: CKRecord?
    do {
      record = try await cloud.downloadFile(coordinator.recordID(name)) { board.set(key, .downloading($0)) }
    } catch where SyncFault(error) == .rejected && !Task.isCancelled {
      await coordinator.failed(error)
      throw FileFetchFailure.refused(error.brief)
    }
    try Task.checkCancellation()
    guard let record else { throw FileFetchFailure.gone }
    await coordinator.downloadedFile(bytes: attachment.byteCount)
    do {
      guard let file = (record[RecordMapper.fileKey] as? CKAsset)?.fileURL else { throw CueStoreError.notFound }
      try files.adopt(fileAt: file, key: key)
      guard let url = await files.used(key) else { throw CueStoreError.notFound }
      return url
    } catch let error as CueStoreError {
      await coordinator.report(.damaged, detail: "\(error)", kind: .incoming, recordType: Table.attachments.rawValue, recordName: name)
      throw FileFetchFailure.damaged
    }
  }

  private func trim() async {
    untrimmed = 0
    do { try await files.trim(to: Self.cacheLimit) } catch { await coordinator.failed(error) }
  }
}
