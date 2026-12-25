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

    @Test func 别的设备的文件先到记录_手机只自动取小的_大的用到时取() async throws {
        let small = pngData(width: 8, height: 8)
        let big = Data(repeating: 7, count: FileFetcher.phoneAutoLimit + 1)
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
        try await eventually("小文件自动取到") { files.fileURL(for: smallKey) != nil }
        #if os(macOS)
        try await eventually("Mac 大文件也自动取") { files.fileURL(for: bigKey) != nil }
        #else
        try await eventually("自动取的都结束了") { services.syncing.fileTransfers.isEmpty }
        #expect(files.fileURL(for: bigKey) == nil)
        #endif

        let url = try await services.syncing.fetchFile(bigKey)
        #expect(try Data(contentsOf: url) == big)
        #expect(try Data(contentsOf: try #require(files.fileURL(for: smallKey))) == small)
    }
}
