import CloudKit
import CueStore
@testable import CueSync
import Foundation
import Synchronization
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct SyncAccountTests {
    let cloud = SimulatedCloud([CKRecord.peerFloor(CueStore.peerFloor)])
    let accountChanges = NotificationCenter()

    @Test
    func 没登录iCloud时_提示登录_记的不传_登上后自动传出() async throws {
        await cloud.setAccount(.noAccount)
        let app = start()
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        try await eventually("提示登录") { services.syncing.state.status == .noAccount }

        let card = try await workspace.createCard(body: "没登录时记的", in: Project.defaultID)
        await services.upload(card.id)
        await services.syncing.syncNow()
        #expect(await !cloud.saved.contains(name(card)))
        #expect(services.syncing.state.status == .noAccount)

        await cloud.setAccount(.available)
        accountChanges.post(name: .CKAccountChanged, object: nil)
        try await eventually("登上后传出") { await cloud.saved.contains(name(card)) }
    }

    @Test
    func 账号暂时认不了时_提示暂不可用_自己再认_认好后传出() async throws {
        await cloud.setAccount(.temporarilyUnavailable)
        let app = start()
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        try await eventually("提示暂不可用") { services.syncing.state.status == .accountUnavailable }

        let card = try await workspace.createCard(body: "认不了时记的", in: Project.defaultID)
        await services.upload(card.id)
        #expect(await !cloud.saved.contains(name(card)))

        await cloud.setAccount(.available)
        try await eventually("认好后传出") { await cloud.saved.contains(name(card)) }
        try await eventually("不再提示") { services.syncing.state.status == .idle }
    }

    @Test
    func 同步着时账号认不清_认清之前不传_还是原账号就放开() async throws {
        let app = start()
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let before = try await workspace.createCard(body: "认不清之前记的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(before)) }

        await cloud.setAccount(.couldNotDetermine)
        accountChanges.post(name: .CKAccountChanged, object: nil)
        try await eventually("提示认不清") { services.syncing.state.status == .accountUnconfirmed }
        let waiting = try await workspace.createCard(body: "认不清时记的", in: Project.defaultID)
        await services.upload(waiting.id)
        #expect(await !cloud.saved.contains(name(waiting)))

        await cloud.setAccount(.available)
        try await eventually("认清后传出") {
            await services.syncing.syncNow()
            return await cloud.saved.contains(name(waiting))
        }
        try await eventually("回到已同步") { services.syncing.state.status == .idle }
    }

    @Test
    func 一次请求回没登录而账号还在_自己再认一次接着传() async throws {
        let app = start()
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        try await eventually("连上") { services.syncing.state.status == .idle }
        let refused = Mutex(false)
        await cloud.inject(pageSize: .max) { request in
            guard case .upload = request, refused.withLock({ was in defer { was = true }; return !was }) else { return nil }
            return .refused(CKError(.notAuthenticated))
        }
        let card = try await workspace.createCard(body: "凭据短暂失效时记的", in: Project.defaultID)
        try await eventually("传出") { await cloud.saved.contains(name(card)) }
        try await eventually("回到已同步") { services.syncing.state.status == .idle }
    }

    @Test
    func 登出后通知没到_请求先碰到没登录_照样提示登录_登上后传出() async throws {
        let app = start()
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        try await eventually("连上") { services.syncing.state.status == .idle }
        await cloud.setAccount(.noAccount)
        await cloud.inject(pageSize: .max) { _ in .refused(CKError(.notAuthenticated)) }
        let card = try await workspace.createCard(body: "登出后记的", in: Project.defaultID)
        try await eventually("提示登录") { services.syncing.state.status == .noAccount }
        await services.syncing.syncNow()
        await quietPeriod(.seconds(2.5))
        #expect(services.syncing.state.status == .noAccount, "提示留着")

        await cloud.inject(pageSize: .max) { _ in nil }
        await cloud.setAccount(.available)
        accountChanges.post(name: .CKAccountChanged, object: nil)
        try await eventually("登上后传出") { await cloud.saved.contains(name(card)) }
    }

    @Test
    func 关着时换了账号_再打开就等你决定_决定前不传() async throws {
        let app = start()
        let before = try await Workspace(services: app.services).createCard(body: "换账号前记的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(before)) }
        await app.services.sync?.stop()

        await cloud.signIn("另一个账号")
        let services = app.relaunch()
        services.startSync()
        try await eventually("要你决定") { services.syncing.state.status == .needsDecision(.accountSwitched) }
        let waiting = try await Workspace(services: services).createCard(body: "决定之前记的", in: Project.defaultID)
        await services.upload(waiting.id)
        await services.syncing.syncNow()
        #expect(await !cloud.saved.contains(name(waiting)))

        try await services.resolveSync(.uploadLocal)
        try await eventually("传给新账号") { await cloud.saved.contains(name(waiting)) }
    }

    #if os(iOS)
    @Test
    func 挂起期间换了账号没收到通知_回到前台先认出来_旧数据不传() async throws {
        let clock = ManualInstant()
        let foreground = Foreground(away: false, now: clock.now)
        let app = start(foreground)
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let synced = try await workspace.createCard(body: "同步过的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(synced)) }

        await cloud.setUploadsFail(true)
        let pending = try await workspace.createCard(body: "挂起前没传出去的", in: Project.defaultID)
        await services.upload(pending.id)
        foreground.left()
        clock.advance(by: .seconds(60))
        await cloud.signIn("另一个账号")
        await cloud.setUploadsFail(false)

        foreground.returned()
        await services.handleActivation()
        try await eventually("认出新账号、要你决定") { services.syncing.state.status == .needsDecision(.accountSwitched) }
        await services.upload(pending.id)
        #expect(await !cloud.saved.contains(name(pending)))
    }

    /// 挂起期间换了账号（系统的通知不一定有、有也和推送回调谁先谁后不定），新账号在别的设备上用过 CuePad，它的提醒推到这台、把 App 在后台叫醒：
    /// 这一拉先认账号。换了就停下等你决定，本机没传过的不进新账号、新账号的也不并进本机；没换就认一次，照常收、照常传。
    @Test(arguments: [true, false])
    func 离开前台久了被后台推送叫醒_先认账号再收再传(换了账号 switched: Bool) async throws {
        let clock = ManualInstant()
        let foreground = Foreground(away: false, now: clock.now)
        let app = start(foreground)
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let synced = try await workspace.createCard(body: "同步过的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(synced)) }
        await cloud.setUploadsFail(true)
        let pending = try await workspace.createCard(body: "离线时记的", in: Project.defaultID)
        await services.upload(pending.id)

        foreground.left()
        clock.advance(by: .seconds(60))
        if switched { await cloud.signIn("另一个账号") }
        let other = TestApp(sync: .built { [cloud] in CloudSync(store: $0) { cloud } })
        other.services.startSync()
        let theirs = try await Workspace(services: other.services).createCard(body: "另一台上记的", in: Project.defaultID)
        await cloud.setUploadsFail(false)
        try await eventually("另一台的传上去") { await cloud.saved.contains(name(theirs)) }

        let result = await services.refreshFromPush()
        if switched {
            #expect(services.syncing.state.status == .needsDecision(.accountSwitched))
            #expect(result == .failed)
            #expect(try await services.store.card(theirs.id) == nil, "新账号的并进了本机")
            await services.upload(pending.id)
            #expect(await !cloud.saved.contains(name(pending)), "本机没传过的传进了新账号")
        } else {
            #expect(result == .newData)
            #expect(try await services.store.card(theirs.id)?.body == "另一台上记的")
            try await eventually("离线时记的传出") { await cloud.saved.contains(name(pending)) }
        }
    }

    /// 审读：离开前台久了回来，回前台那一声之后、变活跃之前别处先用云（记下他来到这台、门铃接上）碰到过期、起了一次认；
    /// 变活跃时（`activated`）这次认是回来之后才发的，不该作废另认。
    @Test
    func 审读_过期后回前台_变活跃前别处已起了认_变活跃时不另认() async throws {
        let clock = ManualInstant()
        let foreground = Foreground(away: false, now: clock.now)
        let app = start(foreground)
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let synced = try await workspace.createCard(body: "同步过的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(synced)) }
        let checks = await cloud.accountChecks
        await cloud.setAccountDelay(.milliseconds(500))
        foreground.left()
        clock.advance(by: .seconds(60))
        foreground.returned()
        let arrived = try await workspace.createCard(body: "回来时记的", in: Project.defaultID)
        try await eventually("别处起了认") { await cloud.accountChecks == checks + 1 }
        await services.handleActivation()
        try await eventually("传出") { await cloud.saved.contains(name(arrived)) }
        let after = await cloud.accountChecks
        #expect(after - checks == 1)
    }

    /// 审读：后台头一次传（实时活动的推送地址）碰到过期，等认完再传、当场答传成（`CloudSync.renewIfLapsed`）；
    /// 不等的话当场答没传成，叫它的收尾结束、后台时间交还，App 可能在认完之前就被挂起。
    @Test
    func 审读_离开前台久了_后台头一次传_等认完当场答传成() async throws {
        let clock = ManualInstant()
        let foreground = Foreground(away: false, now: clock.now)
        let app = start(foreground)
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let synced = try await workspace.createCard(body: "同步过的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(synced)) }
        let checks = await cloud.accountChecks
        foreground.left()
        clock.advance(by: .seconds(60))
        let pending = try await workspace.createCard(body: "推送地址", in: Project.defaultID)

        let accepted = await services.sync?.send(recordNames: [name(pending)])
        #expect(accepted == true)
        #expect(await cloud.saved.contains(name(pending)))
        #expect(await cloud.accountChecks == checks + 1)
    }

    /// 推送订阅建在当前账号的私有库里，和数据一样等账号认好再动：离开前台久了回来改推送开关，先认账号再改订阅；
    /// 闸门关着时改的不丢，认好后照最新的开关改。
    @Test
    func 离开前台久了改推送开关_先认账号再改订阅_改的不丢() async throws {
        let clock = ManualInstant()
        let foreground = Foreground(away: false, now: clock.now)
        let app = start(foreground)
        try await eventually("订阅建好") { await !cloud.alertSubscriptions.isEmpty }
        let before = Set(await cloud.alertSubscriptions.keys)
        foreground.left()
        clock.advance(by: .seconds(60))
        foreground.returned()
        await cloud.setAccountDelay(.seconds(1))
        let (listed, names) = (await cloud.subscriptionsListed.count, await cloud.namesAsked)

        try await app.services.store.setPushAlerts(.waitingForUser, on: false)
        try await eventually("订阅照新开关改好") { Set(await cloud.alertSubscriptions.keys) != before }
        let asked = await cloud.subscriptionsListed[listed]
        #expect(asked > names, "改订阅之前没认账号")
    }

    /// 限流按设备算：推送订阅与拉取、上传守同一个重试时刻，谁被限都一样。
    @Test(arguments: [true, false])
    func 被限流时改推送开关_到点前一个请求也不发_到点后订阅照新开关改好(拉取先被限 pullFirst: Bool) async throws {
        let app = start()
        let services = app.services!
        try await eventually("订阅建好") { await !cloud.alertSubscriptions.isEmpty }
        try await eventually("连上") { services.syncing.state.status == .idle }
        let before = Set(await cloud.alertSubscriptions.keys)
        let throttle = Throttle(on: pullFirst ? .changes : .subscriptions)
        await cloud.inject(pageSize: .max) { throttle.answer($0) }

        if pullFirst { await services.syncing.syncNow() }
        try await services.store.setPushAlerts(.waitingForUser, on: false)
        if !pullFirst {
            try await eventually("订阅被限") { if case .failed = services.syncing.state.alerts { true } else { false } }
            await services.syncing.syncNow()
        }
        try await eventually("到点") { throttle.isOver }
        #expect(throttle.early == [], "到点前到了服务器的请求")
        if pullFirst { try await eventually("订阅照新开关改好") { Set(await cloud.alertSubscriptions.keys) != before } }
    }

    @Test
    func 停在账号换了时在系统设置里登回原来的_通知没到_回到前台自己接着传() async throws {
        let app = start()
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let synced = try await workspace.createCard(body: "同步过的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(synced)) }
        await cloud.signIn("另一个账号")
        accountChanges.post(name: .CKAccountChanged, object: nil)
        try await eventually("要你决定") { services.syncing.state.status == .needsDecision(.accountSwitched) }
        let waiting = try await workspace.createCard(body: "停着时记的", in: Project.defaultID)

        await cloud.signIn("simulated")
        await services.handleActivation()
        try await eventually("接着传") { await cloud.saved.contains(name(waiting)) }
        try await eventually("回到已同步") { services.syncing.state.status == .idle }
    }

    /// 限流按设备算：推送订阅与拉取、上传守同一个重试时刻，谁被限都一样。
    @Test(arguments: [true, false])
    func 被限流时改推送开关_到点前一个请求也不发_到点后订阅照新开关改好(拉取先被限 pullFirst: Bool) async throws {
        let app = start()
        let services = app.services!
        try await eventually("订阅建好") { await !cloud.alertSubscriptions.isEmpty }
        try await eventually("连上") { services.syncing.state.status == .idle }
        let before = Set(await cloud.alertSubscriptions.keys)
        let throttle = Throttle(on: pullFirst ? .changes : .subscriptions)
        await cloud.inject(pageSize: .max) { throttle.answer($0) }

        if pullFirst { await services.syncing.syncNow() }
        try await services.store.setPushAlerts(.waitingForUser, on: false)
        if !pullFirst {
            try await eventually("订阅被限") { if case .failed = services.syncing.state.alerts { true } else { false } }
            await services.syncing.syncNow()
        }
        try await eventually("到点") { throttle.isOver }
        #expect(throttle.early == [], "到点前到了服务器的请求")
        if pullFirst { try await eventually("订阅照新开关改好") { Set(await cloud.alertSubscriptions.keys) != before } }
    }

    @Test
    func 挂起前的认账号还在路上_回到前台另认一次() async throws {
        let clock = ManualInstant()
        let foreground = Foreground(away: false, now: clock.now)
        let app = start(foreground)
        let (services, workspace) = (app.services!, Workspace(services: app.services))
        let synced = try await workspace.createCard(body: "同步过的", in: Project.defaultID)
        try await eventually("传上去") { await cloud.saved.contains(name(synced)) }

        await cloud.setAccount(nil)
        accountChanges.post(name: .CKAccountChanged, object: nil)
        try await eventually("挂起前那次在认") { await cloud.accountChecks >= 2 }
        let pending = try await workspace.createCard(body: "认清之前记的", in: Project.defaultID)
        await cloud.signIn("另一个账号")
        await cloud.setAccount(.available)

        foreground.left()
        clock.advance(by: .seconds(60))
        foreground.returned()
        let began = ContinuousClock.now
        await services.handleActivation()
        #expect(ContinuousClock.now - began < .seconds(5))
        try await eventually("要你决定") { services.syncing.state.status == .needsDecision(.accountSwitched) }
        await services.upload(pending.id)
        #expect(await !cloud.saved.contains(name(pending)))
    }
    #endif

    private func start(_ foreground: Foreground = Foreground(away: false)) -> TestApp {
        let app = TestApp(sync: .built { [cloud, accountChanges] in CloudSync(store: $0, accountChanges: accountChanges, foreground: foreground) { cloud } })
        app.services.startSync()
        return app
    }

    private func name(_ card: Card) -> String { card.id.uuidString.lowercased() }
}

#if os(iOS)
private extension SimulatedCloud.Request {
    nonisolated var isUpload: Bool { if case .upload = self { true } else { false } }
}

/// 头一个这种请求回 429，Retry-After 之前再来的请求都算早到。
nonisolated final class Throttle: Sendable {
    enum Kind { case changes, subscriptions }
    private let kind: Kind
    private let state = Mutex<(until: ContinuousClock.Instant?, early: [String])>((nil, []))
    var early: [String] { state.withLock { $0.early } }
    var isOver: Bool { state.withLock { $0.until.map { ContinuousClock.now >= $0 } ?? false } }

    init(on kind: Kind) { self.kind = kind }

    func answer(_ request: SimulatedCloud.Request) -> SimulatedCloud.Fault? {
        let limited = switch (kind, request) {
        case (.changes, .changes), (.subscriptions, .subscriptions): true
        default: false
        }
        return state.withLock { state in
            guard let until = state.until else {
                guard limited else { return nil }
                state.until = .now + .seconds(2)
                return .refused(CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 2.0]))
            }
            // 改开关那一下写的库与动订阅同时发出，那次上传不算早到
            if ContinuousClock.now < until, kind == .changes || !request.isUpload { state.early.append("\(request)") }
            return nil
        }
    }
}
#endif

/// 只给 `Foreground` 用的钟：离开前台多久由用例拨，不真等。
nonisolated final class ManualInstant: Sendable {
    private let current = Mutex(ContinuousClock.now)
    var now: @Sendable () -> ContinuousClock.Instant { { self.current.withLock { $0 } } }
    func advance(by duration: Duration) { current.withLock { $0 += duration } }
}
