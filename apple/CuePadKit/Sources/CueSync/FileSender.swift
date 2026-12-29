import CloudKit
import CueStore
import Foundation
import os

/// 大文件传几十秒，同一刻写下的别的记录不跟着等（`sync-bench.py files` 量的就是这个）。
///
/// 上传是长期操作（`FileCloud.uploadFile`）：App 退出后系统接着传，下次开始时先接上（`resume`），接上的那几条不再另传。
/// 在路上的只记在协调器（`SyncCoordinator.fileUploads`）。
///
/// 属于一代（`SyncGeneration`）。`stop` 之后不再开始新的上传、不再补位；在途的上传不取消（交给系统的长期操作，退出后系统接着传完），
/// 但本代不再等它：放回（`fileDone`）、清进度、结果到了也不记账，`stop` 返回时本代在协调器里什么都不留。这几条仍是待推送，由下一代重传。
/// 理由：换账号后处理（`CloudSync.resolve`）时，旧账号那次上传的结果若照常记账，会被记成新账号已收下，新账号就永远收不到这个文件
/// （协调器那时已重新开始，`sent` 分不出结果属于哪个账号）。代价：同一条可能被新旧两次上传先后送到同一个账号，后到的那次以版本冲突被拒，
/// 协调器带上服务器版本后不再重传（替身测过这条路径；真实 CloudKit 里长期操作被放手后的落账未验证）。
/// 否决的做法：旧结果照常记账、靠停下的协调器拒收——`resolve` 在旧结果回来之前就让协调器重新开始了，拒收不成立。
actor FileSender {
  static let parallel = 2
  private static let log = Logger(subsystem: AppIdentity.id, category: "sync")

  private let cloud: any FileCloud & RecordUploader
  private let coordinator: SyncCoordinator
  private let board: TransferBoard
  private let ready: @Sendable () async -> Bool
  private let generation: SyncGeneration
  private var stopped: Bool { generation.isOver }
  private var tasks: [Task<Void, Never>] = []
  private var uploads: [UUID: Task<Void, Never>] = [:]
  private var filling = false
  private var refill = false

  init(
    cloud: any FileCloud & RecordUploader, coordinator: SyncCoordinator, board: TransferBoard, generation: SyncGeneration = SyncGeneration(),
    ready: @escaping @Sendable () async -> Bool
  ) {
    self.cloud = cloud
    self.coordinator = coordinator
    self.board = board
    self.generation = generation
    self.ready = ready
  }

  func start() async {
    let changes = await coordinator.store.syncChanges()
    guard !stopped else { return }
    let due = coordinator.retryDue.stream()
    tasks = [
      Task { for await change in changes where change.tables.contains(.attachments) { await self.fill() } },
      Task { for await _ in due { await self.fill() } },
    ]
    await resume()
    await fill()
  }

  func stop() async {
    generation.end()
    let running = tasks + Array(uploads.values)
    tasks = []
    running.forEach { $0.cancel() }
    for task in running { await task.value }
  }

  private func send(_ records: [CKRecord], _ upload: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> SentRecords) {
    let id = UUID()
    uploads[id] = Task {
      defer { uploads[id] = nil }
      guard !stopped else { return await release(records) }
      await finish(records, upload)
    }
  }

  private func resume() async {
    guard !stopped else { return }
    do {
      for upload in try await cloud.resumedFileUploads() {
        let records = upload.records
        await coordinator.filesResumed(records.map(\.recordID.recordName))
        Self.log.notice("接上上次没交回结果的文件上传：\(records.count, privacy: .public) 条")
        send(records) { progress in try await upload.result(progress) }
      }
    } catch {
      Self.log.notice("没能列出上次的文件上传：\(error.brief, privacy: .public)")
    }
  }

  private func fill() async {
    if filling {
      refill = true
      return
    }
    filling = true
    defer { filling = false }
    repeat {
      refill = false
      await fillOnce()
    } while refill && !stopped
  }

  private func fillOnce() async {
    guard !stopped, await coordinator.fileUploads.count < Self.parallel else { return }
    let pending: [String]
    do { pending = try await coordinator.store.pendingAttachments() } catch {
      await coordinator.failed(error)
      return
    }
    guard !pending.isEmpty else { return await coordinator.filesFit() }
    guard await coordinator.admits(.fileUpload), await coordinator.canSync, await ready() else { return }
    for name in pending {
      guard !stopped, await coordinator.fileUploads.count < Self.parallel else { return }
      let taken: CKRecord?
      do { taken = try await coordinator.takeFile(name) } catch { return }
      guard let record = taken else { continue }
      guard !stopped else { return await release([record]) }
      send([record]) { [cloud] progress in try await cloud.uploadFile(record, progress: progress) }
    }
  }

  private func finish(_ records: [CKRecord], _ upload: @escaping @Sendable (@escaping @Sendable (Double) -> Void) async throws -> SentRecords) async {
    let keys = records.compactMap { RecordMapper.row(from: $0)?.attachmentKey }
    let board = board, generation = generation, zoneEpoch = await coordinator.zoneEpoch
    for key in keys { board.set(key, .uploading(0)) }
    let job = Task { try await upload { fraction in if !generation.isOver { keys.forEach { board.set($0, .uploading(fraction)) } } } }
    do {
      var sent = try await generation.outcome(of: job)
      guard !stopped else { return await release(records) }
      let full = sent.failedSaves.filter { SyncFault($0.error) == .account(.quotaExceeded) }
      sent.failedSaves.removeAll { SyncFault($0.error) == .account(.quotaExceeded) }
      if let first = full.first { await coordinator.holdFiles(first.error) }
      let outcome = await coordinator.sent(sent, for: OutgoingBatch(saves: records, deletes: [], zoneEpoch: zoneEpoch))
      guard !outcome.paused else { return await release(records) }
      if outcome.outdated {
        await release(records)
        return await fill()
      }
      for record in sent.saved {
        do { try await coordinator.store.attachmentUploaded(record.recordID.recordName) } catch {
          Self.log.error("附件的保底没能删：\(error.brief, privacy: .public)")
        }
      }
      if !sent.saved.isEmpty { await coordinator.filesFit() }
      if let fault = outcome.fault { await coordinator.hold(fault, waiting: false) } else if !sent.saved.isEmpty { await coordinator.progressed() }
    } catch where stopped {
      return await release(records)
    } catch {
      await failed(error)
    }
    await release(records)
    await fill()
  }

  private func release(_ records: [CKRecord]) async {
    for record in records {
      if let key = RecordMapper.row(from: record)?.attachmentKey { board.clear(key) }
      await coordinator.fileDone(record.recordID.recordName)
    }
  }

  private func failed(_ error: any Error) async {
    if SyncFault(error) == .account(.quotaExceeded) { return await coordinator.holdFiles(error) }
    if let error = error as? CKError, [.zoneNotFound, .userDeletedZone].contains(error.code) {
      await coordinator.zoneMissing(deletedByUser: error.code == .userDeletedZone)
      return
    }
    await coordinator.hold(await coordinator.failed(error), waiting: false)
  }
}
