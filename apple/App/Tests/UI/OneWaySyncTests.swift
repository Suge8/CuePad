#if os(iOS)
import CloudKit
import CueStore
@testable import CueSync
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad

/// 传不出去、收得到是两件事：iCloud 空间满时上传不成、拉取照常；一条被服务器拒收时别的照传。
@MainActor
@Suite(.releasesLibraries)
struct OneWaySyncTests {
    /// 只有这台连 iCloud 会出毛病，另一台 Mac 直接连 `inner`。
    actor Line: SimulatedCloudWrapper {
        let inner: SimulatedCloud
        private var refusal: CKError?
        private var refused: Set<String>?
        private var pullError: CKError?
        private var down = false
        private var stalled = false
        private var pullsStalled = false

        init(_ inner: SimulatedCloud) { self.inner = inner }

        /// `only` 没给时每条都拒收
        func refuse(_ error: CKError.Code, only names: Set<String>? = nil) { (refusal, refused) = (CKError(error), names) }
        func failPulls(_ error: CKError) { pullError = error }
        func setDown(_ down: Bool) { self.down = down }
        func setStalled(_ stalled: Bool) { self.stalled = stalled }
        func setPullsStalled(_ stalled: Bool) { pullsStalled = stalled }

        func changes(since token: Data?, keys: [String]) async throws -> ZoneChangeBatch {
            while pullsStalled { try await Task.sleep(for: .milliseconds(20)) }
            if down { throw CKError(.networkFailure) }
            if let pullError { throw pullError }
            return try await inner.changes(since: token, keys: keys)
        }

        func upload(saving: [CKRecord], deleting: [CKRecord.ID]) async throws -> SentRecords {
            while stalled { try await Task.sleep(for: .milliseconds(20)) }
            if down { throw CKError(.networkFailure) }
            guard let refusal else { return await inner.upload(saving: saving, deleting: deleting) }
            let turnedAway = { (id: CKRecord.ID) in self.refused?.contains(id.recordName) ?? true }
            var sent = await inner.upload(saving: saving.filter { !turnedAway($0.recordID) }, deleting: deleting.filter { !turnedAway($0) })
            sent.failedSaves += saving.filter { turnedAway($0.recordID) }.map { ($0, refusal) }
            sent.failedDeletes += deleting.filter(turnedAway).map { ($0, refusal) }
            return sent
        }
    }

    let cloud: SimulatedCloud
    let line: Line
    let app: TestApp
    var services: AppServices { app.services }
    let workspace: Workspace
    /// Cue 值班的另一台 Mac，跑着会话 atlas
    let mac: Fixture
    let macSync: CloudSync
    private let following: Task<Void, Never>

    init() async throws {
        let cloud = SimulatedCloud([.peerFloor(CueStore.peerFloor)]), line = Line(cloud)
        (self.cloud, self.line) = (cloud, line)
        app = TestApp(sync: .built { CloudSync(store: $0) { line } })
        workspace = Workspace(services: app.services)
        mac = try Fixture(host: "mac-b")
        macSync = CloudSync(store: mac.store) { cloud }
        let workspace = workspace, services = app.services!
        following = Task { await workspace.followCue() }

        _ = try await mac.store.recordMacAgents(host: "mac-b", name: "Studio", [MacAgent(kind: .pi, model: nil, models: [])])
        try await mac.store.recordMacPresence(host: "mac-b", bootID: TestBoot.id) { true }
        _ = try await mac.store.updateCueProfile {
            $0.hostID = "mac-b"
            $0.enabledAt = .now
        }
        try await runs("atlas", .settled)
        await macSync.start()
        try await macSync.syncNow()
        await macSync.push()

        services.startSync()
        services.startSpeechClock()
        services.startSessionFeed()
        try await eventually("读到另一台 Mac 上的 Cue") {
            await services.syncing.syncNow()
            return workspace.cue.hostID == "mac-b" && services.syncing.state.status == .idle && services.sessionFeed.live.contains { $0.state.sessionID == "atlas" }
        }
    }

    private func runs(_ session: String, _ state: WorkState) async throws {
        try await mac.store.runtimeRecorder(on: "mac-b", boot: TestBoot.id, minInterval: .zero, timing: .system)
            .update(sessionID: session, state: state, title: session, hosted: true)
    }

    private func finish() async {
        following.cancel()
        await macSync.stop()
    }

    private func fillUp() async throws {
        await line.refuse(.quotaExceeded)
        _ = try await workspace.createCard(body: "传不上去的", in: Project.defaultID)
        try await eventually("空间满") { services.syncing.state.status == .quotaExceeded }
    }

    private func show(_ view: some View) throws -> ShownWindow {
        try ShownWindow(view.padding(24).modifier(PaletteProvider()).environment(workspace).environment(services).environment(PanelHost()))
    }

    private func reads(_ view: some View, _ what: String, until ready: (String) -> Bool) async throws {
        let window = try show(view)
        defer { window.close() }
        var shown = ""
        do {
            try await eventually(what) {
                shown = try window.text()
                return ready(shown)
            }
        } catch { Issue.record(error, "\(what)：画着「\(shown)」") }
    }

    @Test func 空间满时_那台Mac关了_说它没开也不往那发_断网后说连不上() async throws {
        try await fillUp()
        try await mac.store.recordMacPresence(host: "mac-b", bootID: TestBoot.id) { false }
        await macSync.push()
        await services.syncing.syncNow()

        let status = CueStatusLine(font: .system(size: 24))
        try await reads(status, "说那台没开") { $0.contains("Studio") && $0.contains("没开") }
        let atlas = try #require(services.sessionFeed.live.first { $0.state.sessionID == "atlas" }).state
        await #expect { try await services.rename(atlas, to: "新名字") } throws: { "\($0.localizedDescription)".contains("没开") }

        await line.setDown(true)
        await services.syncing.syncNow()
        try await reads(status, "说连不上") { $0.contains("连不上") }
        await finish()
    }

    @Test func 空间满时_拉取一直被拒_页头说空间不足_不停着旧的数() async throws {
        try await fillUp()
        await line.failPulls(CKError(.serverRejectedRequest))
        await services.syncing.syncNow()
        try await eventually("拉取被拒") { services.syncing.state.issues.contains { $0.kind == .request } }

        try await reads(CueStatusLine(tally: true, font: .system(size: 24)), "说空间不足") { $0.contains("空间不足") }
        await finish()
    }

    @Test func 空间满时断过网_网回来先被限流_还没拉成照样说连不上() async throws {
        try await fillUp()
        await line.setDown(true)
        await services.syncing.syncNow()
        try await eventually("连不上") { services.syncing.state.status == .offline }

        await line.failPulls(CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 30.0]))
        await line.setDown(false)
        await services.syncing.syncNow()
        await quietPeriod(.milliseconds(500))
        try await reads(CueStatusLine(tally: true, font: .system(size: 24)), "说连不上") { $0.contains("连不上") }
        await finish()
    }

    @Test func 断过网又连上_拉完之前不写断开前的数() async throws {
        try await runs("beacon", .thinking)
        await macSync.push()
        await services.syncing.syncNow()
        let header = try show(CueStatusLine(tally: true, font: .system(size: 24)))
        defer { header.close() }
        try await eventually("写着一条在干活") { try header.text().contains("工作中") }

        await line.setDown(true)
        await services.syncing.syncNow()
        try await eventually("说连不上") { try header.text().contains("连不上") }
        workspace.cue.draft = ComposerDraft(text: "顺便看看登录回调")
        await workspace.speak(to: .cue, from: Bindable(workspace.cue).draft) { $0.stored }.value

        await line.setPullsStalled(true)
        await line.setDown(false)
        NetworkReturns.simulateReturn()
        var shown: [String] = []
        try await eventually("说在同步") {
            shown.append(try header.text())
            return shown.last?.contains("正在同步") == true
        }
        #expect(!shown.contains { $0.contains("工作中") }, "依次画着 \(shown)")

        await line.setPullsStalled(false)
        try await eventually("拉完再写") { try header.text().contains("工作中") }
        await finish()
    }

    @Test func 一张灵感被拒收后_对Cue说的话照样传出_不说先留着() async throws {
        let card = try await services.store.createCard(body: "服务器不收的")
        await line.refuse(.invalidArguments, only: [card.id.uuidString.lowercased()])
        await services.syncing.syncNow()
        try await eventually("这一张没传上") { services.syncing.state.status == .failed }

        await line.setStalled(true)
        workspace.cue.draft = ComposerDraft(text: "顺便看看登录回调")
        await workspace.speak(to: .cue, from: Bindable(workspace.cue).draft) { $0.stored }.value
        let said = try #require(try await services.store.cueMessages().last { $0.author == .known(.you) })
        let bubble = SpeechBubble(said: .cue(said, host: "mac-b"), box: Bindable(workspace.cue).draft, look: .cue(joined: false)) { _ in
            MessageActions(text: said.text, kind: .cue)
        }
        try await reads(bubble, "只有这句话") { $0.contains("登录回调") && !$0.contains("留在这里") }

        await line.setStalled(false)
        try await eventually("传到 iCloud") { await cloud.saved.contains(said.id.uuidString.lowercased()) }
        #expect(services.syncing.state.status == .failed)
        await finish()
    }
}
#endif
