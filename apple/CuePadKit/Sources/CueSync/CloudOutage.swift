import CloudKit
import CueStore
import Foundation
import Synchronization

#if DEBUG
/// 同步测量连的云（`sync-bench.py`，只经 `DebugHooks.cloudSync` 用；只在带 DEBUG 条件的构建里：Debug 与 perf 的 Release，xc.sh 给整个构建连 Kit 带上 DEBUG）：默认是几个进程共用的模拟云（`SharedCloud`），
/// 确认时才连真的 iCloud 开发环境，这时请求数有上限（`budget`：用满就当断网，不再打 iCloud，脚本据此收场）。
/// 断网开关（`sync-bench.py offline`）：只让这个进程的请求失败，不碰机器的网络、别的进程与正式版。
/// `path: true` 是真断网：路径监视器（`NetworkReturns`）跟着报没网、恢复时报一次网络回来；`false` 是路径一直可用、只是 iCloud 连不上。
public enum CloudOutage {
  private static let down = Atomic<Bool>(false)
  private static let spent = Atomic<Int>(0)
  private static let timings = Mutex<[String: [Double]]>([:])

  public static func set(_ isDown: Bool, path: Bool = false) {
    down.store(isDown, ordering: .relaxed)
    if path { NetworkReturns.simulate(online: !isDown) }
  }

  /// 换网：一直有网，路径变了
  public static func switchPath() { NetworkReturns.simulateReturn() }

  public static func cloudSync(store: CueStore, shared: URL?, budget: Int?) -> CloudSync {
    CloudSync(store: store, foreground: .app) {
      if let shared { return Cut(base: SharedCloud(directory: shared), budget: nil) }
      return Cut(base: CloudDatabase(container: CKContainer(identifier: AppIdentity.iCloudContainer), zoneID: CloudSync.zoneID), budget: budget)
    }
  }

  public static var requests: Int { spent.load(ordering: .relaxed) }
  public static var requestTimings: [String: [Double]] { timings.withLock { $0 } }

  private struct Cut: SyncCloud {
    let base: any SyncCloud
    let budget: Int?

    private var now: any SyncCloud { cut ? UnreachableCloud() : base }

    private var cut: Bool {
      if down.load(ordering: .relaxed) { return true }
      let used = spent.wrappingAdd(1, ordering: .relaxed).newValue
      return budget.map { used > $0 } ?? false
    }

    private func reachable() throws {
      if cut { throw UnreachableCloud.failure }
    }

    func accountStatus() async throws -> CKAccountStatus { try await timed("other") { try reachable(); return try await base.accountStatus() } }
    func accountName() async throws -> String { try await timed("other") { try reachable(); return try await base.accountName() } }
    func relaySecret() async throws -> Data { try await timed("other") { try await now.relaySecret() } }
    func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
      try await timed("fetch") { try await now.changes(since: token, keys: keys) }
    }
    func records(_ ids: [CKRecord.ID], keys: [String]) async throws -> [CKRecord] {
      try await timed("records") { try await now.records(ids, keys: keys) }
    }
    func records(of type: String, after cursor: Data?) async throws -> RecordPage {
      try await timed("records") { try await now.records(of: type, after: cursor) }
    }
    func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
      try await timed("upload") { try await now.upload(saving: saving, deleting: deleting) }
    }
    func uploadFile(_ record: CKRecord, progress: @escaping @Sendable (Double) -> Void) async throws -> SentRecords {
      try await timed("file-upload") { try await now.uploadFile(record, progress: progress) }
    }
    func resumedFileUploads() async throws -> [ResumedUpload] { try await timed("other") { try await now.resumedFileUploads() } }
    func downloadFile(_ id: CKRecord.ID, progress: @escaping @Sendable (Double) -> Void) async throws -> CKRecord? {
      try await timed("file-download") { try await now.downloadFile(id, progress: progress) }
    }
    func saveZone() async throws { try await timed("other") { try await now.saveZone() } }
    func zones() async throws -> [CKRecordZone.ID] { try await timed("other") { try await now.zones() } }
    func deleteZones(_ zones: [CKRecordZone.ID]) async throws { try await timed("other") { try await now.deleteZones(zones) } }
    func diagnosticChanges(since token: Data?) async throws -> ZoneChangeBatch {
      try await timed("fetch") { try await now.diagnosticChanges(since: token) }
    }
    func uploadDiagnostics(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
      try await timed("upload") { try await now.uploadDiagnostics(saving: saving, deleting: deleting) }
    }
    func subscriptions() async throws -> [CKSubscription.ID: CKSubscription] { try await timed("other") { try await now.subscriptions() } }
    func save(_ subscription: CKSubscription) async throws { try await timed("other") { try await now.save(subscription) } }
    func delete(_ id: CKSubscription.ID) async throws { try await timed("other") { try await now.delete(id) } }

    private func timed<T>(_ kind: String, _ body: () async throws -> T) async throws -> T {
      let began = ContinuousClock.now
      defer {
        let took = (ContinuousClock.now - began) / .seconds(1)
        timings.withLock { $0[kind, default: []].append(took) }
      }
      return try await body()
    }
  }
}
#endif
