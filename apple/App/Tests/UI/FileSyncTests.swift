import CloudKit
import CryptoKit
import CueStore
import CueText
@testable import CueSync
import Foundation
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct FileSyncTests {
    let directory = TestLibraries.makeDirectory()

    private func attachment(_ data: Data, format: String) throws -> (record: CKRecord, key: String) {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = directory.appending(path: "upload-\(UUID().uuidString)")
        try data.write(to: file)
        let now = Int64(Date.now.timeIntervalSince1970 * 1000)
        let record = CKRecord(recordType: "attachments", recordID: CKRecord.ID(recordName: UUID().uuidString.lowercased(), zoneID: CloudSync.zoneID))
        for (field, value) in [("hash", hash as NSString), ("byteCount", data.count as NSNumber), ("format", format as NSString),
                               ("createdAt", now as NSNumber), ("modifiedAt", now as NSNumber)] as [(String, any CKRecordValue)] {
            record[field] = value
        }
        record[RecordMapper.fileKey] = CKAsset(fileURL: file)
        return (record, AttachmentKey.make(hash: hash, format: format))
    }

    @Test func 空间满时把没传上的附件删了_空间已满的提示随即收掉() async throws {
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor)])
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = app.services!
        let key = try services.store.files.store(pngData(width: 8, height: 8))
        let card = try await Workspace(services: services).createCard(body: "带图的\n\n\(CueFormat.imageMarkup(key: key))", in: Project.defaultID)
        let files = Set(try RawDB(services.location.databaseURL).rows("SELECT id FROM attachments").compactMap(\.first))
        #expect(files.count == 1)
        await cloud.inject(pageSize: .max) { request in
            guard case .upload(let ids) = request else { return nil }
            return .failing(Dictionary(uniqueKeysWithValues: ids.filter { files.contains($0.recordName) }.map { ($0, CKError(.quotaExceeded)) }))
        }
        services.startSync()
        try await eventually("提示空间已满") { services.syncing.state.filesOverQuota }

        try await services.store.purgeCard(card.id)
        try await eventually("没有要传的附件了，提示收掉") { !services.syncing.state.filesOverQuota }
    }

    @Test func 发过的附件到期清掉了_说已清理_不一直等下载() async throws {
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor)])
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = app.services!
        let key = String(repeating: "ab", count: 32) + ".png"
        try await services.store.addCueMessage(.you, text: "看看这张\n\n\(CueFormat.imageMarkup(key: key))")
        try RawDB(services.location.databaseURL).exec("UPDATE cueMessages SET createdAt = 1000")
        services.startSync()
        try await eventually("同步拉完一遍") { services.syncing.state.reconciled }

        await #expect(throws: FileFetchFailure.cleaned) { try await services.original(key, .needed) }
        try await eventually("界面说已清理") { FileStatus.trouble(key, services.syncing) == String(localized: "已清理") }
    }

    @Test(arguments: [true, false]) func 没登录iCloud时_同步过的不清附件_从没同步过的照清(synced: Bool) async throws {
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor)])
        await cloud.setAccount(.noAccount)
        let clock = ManualTiming()
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing)
        let services = app.services!, database = RawDB(services.location.databaseURL)
        let hash = String(repeating: "ab", count: 32), key = hash + ".png"
        try await services.store.addCueMessage(.you, text: "看看这张\n\n\(CueFormat.imageMarkup(key: key))")
        try database.exec("""
            UPDATE cueMessages SET createdAt = 1000;
            INSERT INTO attachments (id, hash, byteCount, format, createdAt, modifiedAt) VALUES ('\(UUID().uuidString.lowercased())', '\(hash)', 1, 'png', 1000, 1000);
            """)
        if synced { try database.exec("INSERT INTO syncRecords (recordName, recordType, pushedModifiedAt) VALUES ('x', 'cards', 1000)") }
        let started = clock.now
        services.startSync()
        services.startDailyCleanup()

        try await eventually("清完，等下一次") { clock.hasSleeper(until: started.addingTimeInterval(synced ? 3_600 : 86_400)) }
        #expect(try await services.store.hasAttachment(key) == synced)
    }

    @Test func 别的设备的文件先到记录_看到时取小的_点开才取大的() async throws {
        let small = pngData(width: 8, height: 8)
        let big = Data(repeating: 7, count: FileFetcher.unaskedLimit + 1)
        let (smallRecord, smallKey) = try attachment(small, format: "png")
        let (bigRecord, bigKey) = try attachment(big, format: "bin")
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor), smallRecord, bigRecord])
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = app.services!
        let files = services.store.files
        services.startSync()

        try await eventually("记录到了") {
            let small = try await services.store.hasAttachment(smallKey)
            let big = try await services.store.hasAttachment(bigKey)
            return small && big
        }
        #if os(macOS)
        try await eventually("Mac 在后台收全") { files.fileURL(for: smallKey) != nil && files.fileURL(for: bigKey) != nil }
        #else
        let seen = Task { try await services.original(bigKey, .visible) }
        #expect(try Data(contentsOf: await services.original(smallKey, .visible)) == small)
        #expect(files.fileURL(for: bigKey) == nil)
        #expect(try Data(contentsOf: await services.original(bigKey, .needed)) == big)
        #expect(try await seen.value == files.fileURL(for: bigKey))
        #endif
    }

    @Test func 云里的文件坏了_说没取成_再试时重取() async throws {
        let (record, key) = try attachment(pngData(width: 8, height: 8), format: "png")
        let broken = record.copy() as! CKRecord
        let file = directory.appending(path: "broken")
        try Data("坏了".utf8).write(to: file)
        broken[RecordMapper.fileKey] = CKAsset(fileURL: file)
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor), broken])
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = app.services!
        services.startSync()
        try await eventually("记录到了") { try await services.store.hasAttachment(key) }

        await #expect(throws: FileFetchFailure.damaged) { try await services.original(key, .needed) }
        try await eventually("说没取成") { services.syncing.fileTransfers[key] == .failed(.damaged) }

        await cloud.put(record)
        services.syncing.retryFile(key)
        _ = try await services.original(key, .visible)
        try await eventually("取到了就不再说") { services.syncing.fileTransfers[key] == nil }
    }

    @Test func 换了账号等决定时点开的图_定了以后自己取到() async throws {
        let picture = pngData(width: 8, height: 8), accounts = NotificationCenter()
        let (record, key) = try attachment(picture, format: "png")
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor)])
        let app = TestApp(sync: .built { CloudSync(store: $0, accountChanges: accounts) { cloud } })
        let services = app.services!
        services.startSync()
        try await eventually("同步上了") { services.syncing.state.reconciled }

        await cloud.signIn("另一个账号")
        await cloud.put(.peerFloor(CueStore.peerFloor))
        await cloud.put(record)
        accounts.post(name: .CKAccountChanged, object: nil)
        try await eventually("停下等决定") { services.syncing.fileWait == .notSyncing }
        let asked = Task { try await services.original(key, .needed) }
        try await eventually("说在等") { services.syncing.fileTransfers[key] == .waiting }

        try await services.syncing.resolve(.uploadLocal)
        #expect(try Data(contentsOf: await asked.value) == picture)
    }
}
