#if os(iOS)
import CueStore
import CueTestSupport
import Foundation
import Synchronization
import Testing
@testable import CuePad
@testable import CueStore
@testable import CueSync

@MainActor
@Suite(.releasesLibraries)
struct QuotaRefreshTests {
    let app = TestApp(sync: .built { CloudSync.simulated(store: $0, peerFloor: CueStore.peerFloor) })
    var services: AppServices { app.services }
    var store: CueStore { app.services.store }

    private func quotaRequests(in app: TestApp? = nil) async throws -> [DeliveryRequest] {
        try await (app ?? self.app).services.store.deliveryRequests().filter { $0.mode == .known(.quota) }
    }

    /// 一台用过 CuePad 的 Mac（`MacAgents`），在线的写下在线记录
    private func recordMac(_ host: String, online: Bool = true, in app: TestApp? = nil) async throws {
        let store = (app ?? self.app).services.store
        try await store.recordMacAgents(host: host, name: host, [MacAgent(kind: .pi, model: nil, models: [])])
        if online { try await store.recordMacPresence(host: host) { true } }
    }

    private func follow(_ app: TestApp? = nil, until key: [String] = ["mac-x/pi"]) async throws {
        let services = (app ?? self.app).services!
        await services.sync?.start()
        services.startAccountQuotas()
        try await eventually("Mac 到界面") { services.quotaRefreshKey == key }
    }

    @Test func 不在线的Mac不问_在线了才问() async throws {
        try await recordMac("mac-y", online: false)
        try await follow(until: ["mac-y/pi"])

        #expect(await services.refreshQuota(.manual) == nil)
        #expect(try await quotaRequests().isEmpty, "那台 Mac 不在线：不问")

        try await store.recordMacPresence(host: "mac-y") { true }
        let mac = DeliveryExecutor(store: store, hostID: "mac-y", onIssue: { _ in }) { _, _ in .succeeded }
        try await mac.start()
        defer { await mac.stop() }
        #expect(await services.refreshQuota(.manual) == nil)
        #expect(try await quotaRequests().map(\.hostID) == ["mac-y"])
    }

    @Test func 没查到保留原因_冷却内自动不再问_重试照问() async throws {
        try await recordMac("mac-x")
        try await follow()
        let answered = Mutex(0)
        let mac = DeliveryExecutor(store: store, hostID: "mac-x", onIssue: { _ in }) { _, _ in
            answered.withLock { count in
                count += 1
                return count == 1 ? .failed(ShownText("这台 Mac 上没有接入的 Agent")) : .succeeded
            }
        }
        try await mac.start()
        defer { await mac.stop() }

        let failure = await services.refreshQuota(.automatic)
        #expect(failure?.text == "这台 Mac 上没有接入的 Agent")
        guard case .failed(let reason, ["mac-x/pi"], _) = services.accountQuotas.phase else {
            Issue.record("明细里该有没查到的原因：\(services.accountQuotas.phase)")
            return
        }
        #expect(reason.text == "这台 Mac 上没有接入的 Agent")

        #expect(await services.refreshQuota(.automatic) == nil)
        #expect(try await quotaRequests().count == 1)

        #expect(await services.refreshQuota(.manual) == nil)
        #expect(try await quotaRequests().count == 2)
        #expect(services.accountQuotas.phase == .idle)
    }

    @Test func 页面取消不取消查询_同来源并发合并_换来源不受旧冷却限制() async throws {
        try await recordMac("mac-x")
        try await follow()
        let gate = AsyncStream<Void>.makeStream()
        let attempts = Mutex(0)
        let mac = DeliveryExecutor(store: store, hostID: "mac-x", onIssue: { Issue.record("\($0)") }) { _, _ in
            let first = attempts.withLock { count in count += 1; return count == 1 }
            if first {
                for await _ in gate.stream { break }
                return .failed(ShownText("这台 Mac 上没有接入的 Agent"))
            }
            return .succeeded
        }
        try await mac.start()
        let page = Task { await services.refreshQuota(.automatic) }
        try await eventually("Mac 接到查询") { attempts.withLock { $0 } == 1 }
        var entered = false
        let details = Task {
            entered = true
            return await services.refreshQuota(.manual)
        }
        try await eventually("明细加入正在查询的这次") { entered }
        page.cancel()
        gate.continuation.finish()
        let failure = await page.value
        #expect(failure?.text == "这台 Mac 上没有接入的 Agent")
        #expect(await details.value == failure)
        #expect(try await quotaRequests().count == 1)
        guard case .failed(_, ["mac-x/pi"], _) = services.accountQuotas.phase else {
            Issue.record("页面取消后仍应记下这次失败")
            await mac.stop()
            return
        }
        #expect(await services.refreshQuota(.automatic) == nil)
        #expect(try await quotaRequests().count == 1)

        try await recordMac("mac-y")
        try await eventually("来源变为两台 Mac") { services.quotaRefreshKey == ["mac-x/pi", "mac-y/pi"] }
        let other = DeliveryExecutor(store: store, hostID: "mac-y", onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
        try await other.start()
        #expect(await services.refreshQuota(.automatic) == nil)
        #expect(try await quotaRequests().count == 3)
        #expect(services.accountQuotas.phase == .idle)
        await mac.stop()
        await other.stop()
    }

    @Test(arguments: [false, true]) func 查询途中来源变化_取消等待页不启动新查询_冷却对应实际来源(cancelPage: Bool) async throws {
        try await recordMac("mac-x")
        try await follow()
        let gate = AsyncStream<Void>.makeStream()
        let attempts = Mutex(0)
        let firstMac = DeliveryExecutor(store: store, hostID: "mac-x", onIssue: { Issue.record("\($0)") }) { _, _ in
            let first = attempts.withLock { count in count += 1; return count == 1 }
            if first { for await _ in gate.stream { break } }
            return .succeeded
        }
        let secondMac = DeliveryExecutor(store: store, hostID: "mac-y", onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
        let lastMac = DeliveryExecutor(store: store, hostID: "mac-z", onIssue: { Issue.record("\($0)") }) { _, _ in .failed(ShownText("最后连上的 Mac 查询失败")) }
        try await firstMac.start()
        try await secondMac.start()
        try await lastMac.start()
        defer {
            gate.continuation.finish()
            Task { await firstMac.stop(); await secondMac.stop(); await lastMac.stop() }
        }
        let first = Task { await services.refreshQuota(.automatic) }
        try await eventually("第一轮查询已交给 Mac") { attempts.withLock { $0 } == 1 }
        try await recordMac("mac-y")
        try await eventually("第二台 Mac 到达界面") { services.quotaRefreshKey == ["mac-x/pi", "mac-y/pi"] }
        var entered = false
        let waiting = Task {
            entered = true
            return await services.refreshQuota(.automatic)
        }
        try await eventually("来源改变的页面已开始等待") { entered }
        if cancelPage { waiting.cancel() }
        try await recordMac("mac-z")
        try await eventually("最后一台 Mac 到达界面") { services.quotaRefreshKey == ["mac-x/pi", "mac-y/pi", "mac-z/pi"] }
        gate.continuation.finish()
        #expect(await first.value == nil)
        let result = await waiting.value
        let requests = try await quotaRequests()
        if cancelPage {
            #expect(result == nil)
            #expect(requests.count == 1)
            #expect(services.accountQuotas.phase == .idle)
        } else {
            #expect(result?.text == "最后连上的 Mac 查询失败")
            #expect(requests.count == 4)
            #expect(Set(requests.map(\.hostID)) == ["mac-x", "mac-y", "mac-z"])
            #expect(await services.refreshQuota(.automatic) == nil)
            #expect(try await quotaRequests().count == 4, "刚查过的实际来源失败后应冷却，不能再发一批")
        }
    }

    @Test func 离线未确认上传就结束刷新_联网后重试复用原请求() async throws {
        let cloud = ReceiptTests.WeakCloud()
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } })
        let services = app.services!, store = services.store
        try await recordMac("mac-x", in: app)
        try await follow(app)
        await cloud.setDown(true)

        let failure = await services.refreshQuota(.automatic)
        #expect(failure != nil)
        let request = try #require(try await quotaRequests(in: app).first)
        #expect(request.serverAt == nil)
        #expect(request.status == .known(.pending))
        #expect(await cloud.holds(request.id) == false)
        guard case .failed(let reason, ["mac-x/pi"], _) = services.accountQuotas.phase else {
            Issue.record("未确认上传应结束本次刷新并保留原因")
            return
        }
        #expect(reason == failure)

        await cloud.setDown(false)
        let retry = Task { await services.refreshQuota(.manual) }
        _ = try await eventually(store, { try $0.deliveryRequest(request.id)?.serverAt }) { $0 != nil }
        #expect(await cloud.holds(request.id))
        #expect(try await quotaRequests(in: app).map(\.id) == [request.id])
        try await cloud.macAnswers(request.id)
        _ = try await services.sync?.syncNow()
        #expect(await retry.value == nil)
        #expect(services.accountQuotas.phase == .idle)
        #expect(try await store.deliveryRequest(request.id)?.status == .known(.succeeded))
        #expect(try await quotaRequests(in: app).map(\.id) == [request.id])
    }

    @Test func Mac不领取_请求到期后明细显示没查到_可重试() async throws {
        let clock = ManualTiming()
        let cloud = SimulatedCloud(now: { clock.now })
        let app = TestApp(sync: .built { CloudSync(store: $0) { cloud } }, timing: clock.timing)
        let services = app.services!, store = services.store
        try await recordMac("mac-x", in: app)
        try await follow(app)

        let query = Task { await services.refreshQuota(.automatic) }
        let request = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.quota) } }) { $0 != nil })
        _ = try await eventually(store, { try $0.deliveryRequest(request.id)?.serverAt }) { $0 != nil }
        clock.advance(.seconds(DeliveryRequest.phaseLimit + Speech.receiptLimit + 1))

        #expect(await query.value == Speech.unconfirmedReason)
        try await store.recordMacPresence(host: "mac-x") { true }
        guard case .failed(let reason, ["mac-x/pi"], _) = services.accountQuotas.phase else {
            Issue.record("明细里该有没查到的原因：\(services.accountQuotas.phase)")
            return
        }
        #expect(reason == Speech.unconfirmedReason)

        let retry = Task { await services.refreshQuota(.manual) }
        let next = try #require(try await eventually(store, { try $0.deliveryRequests().first { $0.mode == .known(.quota) && $0.id != request.id } }) { $0 != nil })
        _ = try await eventually(store, { try $0.deliveryRequest(next.id)?.serverAt }) { $0 != nil }
        let mac = DeliveryExecutor(store: store, hostID: "mac-x", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { request, _ in
            request.mode == .known(.quota) ? .succeeded : .failed(ShownText("不该有别的请求"))
        }
        try await mac.start()
        defer { await mac.stop() }
        #expect(await retry.value == nil)
        #expect(try await quotaRequests(in: app).count == 2)
        #expect(services.accountQuotas.phase == .idle)
    }
}
#endif
