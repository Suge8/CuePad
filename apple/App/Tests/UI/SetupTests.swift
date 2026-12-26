#if os(macOS)
import CueStore
import CueTestSupport
import Foundation
import SwiftUI
import Testing
@testable import CuePad

@MainActor
@Suite(.releasesLibraries)
struct SetupTests {
    let app = TestApp()
    var services: AppServices { app.services }

    private func launch(reconciled: Bool = true) async throws -> Workspace {
        services.startSync()
        try await app.syncs(reconciled: reconciled)
        return await reopen()
    }

    private func reopen() async -> Workspace {
        let workspace = Workspace(services: services)
        workspace.offerSetup()
        await workspace.recheckAgents()
        return workspace
    }

    private func panel(_ workspace: Workspace) async throws -> (cue: Workspace.SetupCue, rows: [SetupRow]) {
        let here = try await services.store.macAgents(on: TestApp.hostID)
        return (workspace.setupCue(here: here), workspace.setupRows(here: here))
    }

    private func step(_ kind: AgentKind, in rows: [SetupRow]) -> SetupStep? { rows.first { $0.kind == kind }?.step }

    @Test func 首次打开_一键接入检测到的Agent并启用Cue_接着对Cue说的话交给它() async throws {
        try app.install(.pi)
        try app.install(.claudeCode)

        let first = try await launch()
        #expect(first.showsSetup)
        #expect(services.connectableAgents == [.pi, .claudeCode])
        #expect(try await panel(first).cue == .enable)

        #expect(await first.setUp(connecting: services.connectableAgents, enablingCue: true).isEmpty)
        #expect(try await services.store.cueProfile()?.hostID == TestApp.hostID)
        #expect(first.mainRoute == .progress && !first.isSplit)

        app.relaunch()
        #expect(services.isConnected(.pi) && services.isConnected(.claudeCode), "接入记在设置里，重开还在")
        let next = await reopen()
        #expect(!next.showsSetup)
        next.cue.draft = ComposerDraft(text: "整理发布说明")
        await next.sayToCue(from: Bindable(next.cue).draft)?.value
        #expect(try await services.store.cueMessages().map(\.text) == ["整理发布说明"])
    }

    @Test func 一家都没装_推荐ClaudeCode_安装登录启用三步() async throws {
        try app.offersClaudeInstaller()
        let workspace = try await launch()
        #expect(workspace.showsSetup)
        var now = try await panel(workspace)
        #expect(now.cue == .needsAgent)
        #expect(now.rows.lead == .claudeCode && step(.claudeCode, in: now.rows) == .install(nil))
        #expect(now.rows.map(\.kind) == AgentKind.allCases, "顺序同设置页那一排")

        await workspace.installAgent(.claudeCode)
        now = try await panel(workspace)
        #expect(now.rows.first == SetupRow(kind: .claudeCode, step: .logIn(nil)))

        await workspace.logIn(.claudeCode)
        now = try await panel(workspace)
        #expect(now.cue == .enable)
        #expect(now.rows.first == SetupRow(kind: .claudeCode, step: .connect))

        #expect(await workspace.setUp(connecting: [.claudeCode], enablingCue: true).isEmpty)
        #expect(try await services.store.cueProfile()?.runtime == .known(.claudeCode))
    }

    @Test func 打开模型菜单_再问一次这家此刻的模型_没问出来照旧() async throws {
        try app.install(.pi)
        _ = try await launch()
        func models() async throws -> [String]? { try await services.store.macAgents(on: TestApp.hostID).agent(.pi)?.models.map(\.key.id) }
        #expect(try await models() == ["m"])
        try app.install(.pi, models: ["m", "new"])
        services.refreshModels(of: .pi, on: TestApp.hostID)
        try await eventually("新出的模型进了清单") { try await models() == ["m", "new"] }
        try app.install(.pi, signedIn: false)
        try await services.macAgents.refresh(.pi)
        #expect(try await models() == ["m", "new"], "一次没问出来，就把能用的一家当成用不了")
    }

    /// 审查（12-27）：接连打开两家的模型菜单，后一家等的是前一家那一遍，自己没问。
    @Test func 接连打开两家的模型菜单_各问各的() async throws {
        try app.install(.pi)
        try app.installClaude()
        _ = try await launch()
        try app.install(.pi, models: ["m", "new"])
        async let claude: Void = services.macAgents.refresh(.claudeCode)
        async let pi: Void = services.macAgents.refresh(.pi)
        _ = try await (claude, pi)
        #expect(try await services.store.macAgents(on: TestApp.hostID).agent(.pi)?.models.map(\.key.id) == ["m", "new"])
    }

    @Test func 装了没登录_一打开就是登录_不用先点启用再失败() async throws {
        try app.installClaude()
        try app.install(.pi, signedIn: false)
        let workspace = try await launch()
        var now = try await panel(workspace)
        #expect(now.cue == .needsAgent)
        #expect(step(.claudeCode, in: now.rows) == .logIn(nil) && step(.pi, in: now.rows) == .logIn(nil))

        await workspace.logIn(.claudeCode)
        now = try await panel(workspace)
        #expect(now.cue == .enable)
        #expect(step(.claudeCode, in: now.rows) == .connect && step(.pi, in: now.rows) == .logIn(nil))
    }

    @Test func Pi缺够新的NodeJS_先给官网_装上了才给安装() async throws {
        let node = try #require(AgentKind.pi.facts.installPrerequisite)
        let workspace = try await launch()
        func pi() async throws -> SetupStep? { try await panel(workspace).rows.first { $0.kind == .pi }?.step }
        #expect(try await pi() == .needs(node))

        try app.installNode("v20.11.0")
        await workspace.recheckAgents()
        #expect(try await pi() == .needs(node))

        try app.installNode("v22.19.0")
        await workspace.recheckAgents()
        #expect(try await pi() == .install(nil))
    }

    @Test func 装不上或没登录上_就地写原因_可再点() async throws {
        let workspace = try await launch()
        await workspace.installAgent(.claudeCode)
        guard case .install(let why?) = step(.claudeCode, in: try await panel(workspace).rows) else {
            Issue.record("没装上时应仍是安装，带原因")
            return
        }
        #expect(why.contains("No such file"))

        try app.offersClaudeInstaller(loginFails: true)
        await workspace.installAgent(.claudeCode)
        await workspace.logIn(.claudeCode)
        #expect(try await panel(workspace).rows.first == SetupRow(kind: .claudeCode, step: .logIn("没登录成功")))
    }

    @Test func 换新Mac_还没和iCloud对过_不提议在这台启用_对过发现Cue在别处就只管接入() async throws {
        try app.install(.pi)
        let workspace = try await launch(reconciled: false)
        #expect(workspace.showsSetup)
        #expect(try await panel(workspace).cue == .waiting("正在从 iCloud 同步…"))

        let following = Task { await workspace.followCue() }
        defer { await following.stop() }
        _ = try await services.store.updateCueProfile { profile in
            profile.hostID = "mac-old"
            profile.enabledAt = .now
        }
        try await app.syncs()
        try await eventually("Cue 那一行没了") { try await panel(workspace).cue == .none }
        #expect(try await panel(workspace).rows == [SetupRow(kind: .pi, step: .connect)])
    }

    @Test func 没接好就收起_下次打开还弹_接了Agent只差Cue的不弹() async throws {
        try app.install(.pi)
        #expect(try await launch().showsSetup)

        app.relaunch()
        #expect(await reopen().showsSetup, "没接入就收起的，下次打开还在")

        services.connectAgents([.pi])
        app.relaunch()
        #expect(await reopen().showsSetup == false)
    }

    @Test func 停用过Cue的_不弹() async throws {
        try await app.connect(.pi)
        let here = TestApp.hostID
        _ = try await services.store.updateCueProfile { $0.hostID = here }

        #expect(try await launch().showsSetup == false)
    }
}
#endif
