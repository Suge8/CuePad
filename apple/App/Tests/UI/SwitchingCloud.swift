import CloudKit
import CueStore
@testable import CueSync

/// 删除全部数据的某一步答复之后，系统换登了另一个账号；两个账号各有一条同名的订阅（名字是 App 定的）。
actor SwitchingCloud: SimulatedCloudWrapper {
    enum Step: CaseIterable { case zones, deleteZones, subscriptions }

    static let theirs = CKRecord.ID(recordName: "theirs", zoneID: CloudSync.zoneID)
    static var subscription: CKSubscription { CKDatabaseSubscription(subscriptionID: "waiting") }

    let inner = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
    private let step: Step
    private var erasing = false

    init(after step: Step) { self.step = step }

    func zones() async throws -> [CKRecordZone.ID] {
        erasing = true
        let zones = try await inner.zones()
        await passed(.zones)
        return zones
    }

    func deleteZones(_ zones: [CKRecordZone.ID]) async throws {
        try await inner.deleteZones(zones)
        await passed(.deleteZones)
    }

    func subscriptions() async throws -> [CKSubscription.ID: CKSubscription] {
        let listed = try await inner.subscriptions()
        await passed(.subscriptions)
        return listed
    }

    private func passed(_ step: Step) async {
        guard erasing, step == self.step else { return }
        erasing = false
        await inner.signIn("另一个账号")
        await inner.put(CKRecord(recordType: "cards", recordID: Self.theirs))
        await inner.save(Self.subscription)
    }
}
