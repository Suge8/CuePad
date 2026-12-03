#if os(macOS)
import AppKit
import SwiftUI
import CueStore
import Foundation
import Testing
@testable import CuePad
@testable import CueBridge

@Suite(.releasesLibraries)
struct QuotaFlowTests {
    @Test
    func 菜单栏面板每次打开都刷新额度() async throws {
        let app = TestApp(), services = app.services!
        let workspace = Workspace(services: services)
        let following = Task { await workspace.follow() }
        defer { await following.stop() }
        services.connectAgents([.pi])
        let ext = try await app.host.connect("menu-quota", cwd: "/work/quota")
        try await eventually("菜单栏资料库就绪") { workspace.isLibraryReady }
        // leaks --traceTree（2026-11-12，本机输入法是微信输入法时 7/7 不放，云端 runner 上放）：面板成过键盘窗口后，系统输入法的 XPC 连接
        // （IMKXPCServerProxy）经拖放登记攥着面板窗口，候选窗的远程视图经 `-[NSView _commonAwake]` 的通知块攥着输入框，连带环境里的工作区与库（#187）
        LibraryLedger.heldByFramework(services.store, "菜单栏面板成过键盘窗口：系统输入法的连接仍攥着面板与它的输入框，连带环境里的服务与库", intermittent: true)
        let panel = MenuBarPanel()
        panel.setContent(MenuBarPad().environment(workspace).environment(services).modifier(PaletteProvider()))
        defer { panel.hide() }
        for count in 1...2 {
            panel.show(below: NSRect(x: 100, y: 800, width: 20, height: 20))
            try await eventually("第 \(count) 次打开查完额度") {
                ext.received.filter { $0 == "quota" }.count >= count && services.accountQuotas.phase == .idle
            }
            #expect(ext.received.filter { $0 == "quota" }.count == count)
            panel.hide()
            await NextFrame.drawn()
        }
    }

    @Test func 额度失败与过期不变满_换授权不继承旧观测() async throws {
        let app = TestApp()
        let services = app.services!
        let changes = services.bridge.changes()
        services.follow(reporting: { .syncUnavailable(String(describing: $0)) }) { try await services.consumeSessionChanges(changes) }
        services.connectAgents([.pi])
        let ext = try await app.host.connect("quota", cwd: "/work/quota")
        ext.onCommand = { [weak ext] _, command in
            if command["t"] as? String == "quota" {
                ext?.sendQuota(provider: "anthropic", windows: [
                    ["seconds": 18_000, "used": 0.8, "resetsAt": Date.now.addingTimeInterval(3600).timeIntervalSince1970],
                ], complete: true, scope: "account-a")
            }
            return ["ok": true]
        }
        await services.refreshQuota(.manual)
        let observed = try #require(try await eventually(services.store, { try $0.accountQuotas().first }) { $0?.windows.count == 1 })
        #expect(QuotaMeter(observed, at: .now).windows.first?.percent == "20%")

        ext.sendQuota(provider: "anthropic", windows: [], complete: false, scope: "account-a", status: "failed")
        let failed = try #require(try await eventually(services.store, { try $0.accountQuotas().first }) { $0?.status == .failed })
        #expect(!QuotaMeter(failed, at: .now).isCertain)
        #expect(failed.observedAt == observed.observedAt)

        ext.sendQuota(provider: "anthropic", windows: [
            ["seconds": 18_000, "used": 0.8, "resetsAt": Date.now.addingTimeInterval(-1).timeIntervalSince1970],
        ], complete: true, scope: "account-a")
        let expired = try #require(try await eventually(services.store, { try $0.accountQuotas().first }) { $0?.status == .observed && $0?.windows.first?.resetsAt ?? .distantFuture < .now })
        #expect(!QuotaMeter(expired, at: .now).isCertain)

        ext.sendQuota(provider: "anthropic", windows: [], complete: false, scope: "account-b", status: "unobserved")
        let changed = try #require(try await eventually(services.store, { try $0.accountQuotas().first }) { $0?.account?.scope == "account-b" })
        #expect(QuotaMeter(changed, at: .now).windows.isEmpty)
        #expect(changed.observedAt == nil)
    }

    @Test func Pi的授权证明变化不删别家报的额度() async throws {
        let app = TestApp()
        let services = app.services!, store = services.store
        let changes = services.bridge.changes()
        services.follow(reporting: { .syncUnavailable(String(describing: $0)) }) { try await services.consumeSessionChanges(changes) }
        let week = QuotaWindow(seconds: QuotaWindow.week, used: 0.3, resetsAt: .now.addingTimeInterval(86_400))
        try await store.recordQuota(QuotaReport(provider: AgyRuntime.quotaProvider, windows: [week], complete: true, account: AgyRuntime.account, requestedAt: .now), host: services.hostID)
        try await store.recordQuota(QuotaReport(provider: "anthropic", windows: [week], complete: true, account: ModelAccount(kind: .oauth, scope: "account-old"), requestedAt: .now), host: services.hostID)

        let ext = try await app.host.connect("proofs", cwd: "/work/quota")
        let account: [String: Any] = ["kind": "oauth", "scope": "account-new"]
        ext.sendInfo([
            "model": ["provider": "anthropic", "id": "sonnet", "name": "Sonnet", "thinking": ["off"], "account": account],
            "proofs": [["provider": "anthropic", "id": "sonnet", "account": account, "at": Date.now.addingTimeInterval(60).timeIntervalSince1970]],
        ])

        let kept = try await eventually(store, { try $0.accountQuotas().map(\.provider) }) { !$0.contains("anthropic") }
        #expect(kept == [AgyRuntime.quotaProvider])
    }

    /// 一次刷新问每家已接入的：Codex、Grok、Antigravity 各自查到一行，Pi 的扩展报它看得到的号；再刷新还是这几行。
    /// Pi 自带登录看到的 Codex 号与 Codex 自己报的证明不了是同一个号，各占一行。
    @Test func 一次刷新每家各进一行_同一家再报并进原行() async throws {
        let app = TestApp()
        let services = app.services!, store = services.store
        let changes = services.bridge.changes()
        services.follow(reporting: { .syncUnavailable(String(describing: $0)) }) { try await services.consumeSessionChanges(changes) }
        try app.installQuotaAgents()
        services.connectAgents([.pi, .codex, .grok, .agy])
        let ext = try await app.host.connect("pi-quota", cwd: "/work/quota")
        let reset = Date.now.addingTimeInterval(86_400).timeIntervalSince1970
        ext.onCommand = { [weak ext] _, command in
            if command["t"] as? String == "quota" {
                ext?.sendQuota(provider: "openai-codex", windows: [["seconds": QuotaWindow.week, "used": 0.5, "resetsAt": reset]], complete: false)
            }
            return ["ok": true]
        }

        #expect(await services.refreshQuota(.manual) == nil)
        let first = try await eventually(store, { try $0.accountQuotas() }) { $0.count == 4 }
        #expect(Set(first.map(\.reporter)) == [.pi, .codex, .grok, .agy])
        let codex = try #require(first.first { $0.reporter == .codex })
        #expect(codex.windows.map(\.seconds) == [QuotaWindow.week] && codex.windows.first?.used == 0.2 && codex.details?.plan == "Pro")
        let grok = try #require(first.first { $0.reporter == .grok })
        #expect(grok.windows.map(\.seconds) == [QuotaWindow.week] && grok.windows.first?.used == 0.03 && grok.details?.plan == "X Premium+")
        #expect(try #require(first.first { $0.reporter == .agy }).windows.first.map { abs($0.used - 0.67) < 0.001 } == true)
        #expect(first.first { $0.reporter == .pi }?.provider == "openai-codex")

        try app.installQuotaAgents(codexUsed: 40)
        #expect(await services.refreshQuota(.manual) == nil)
        let again = try await eventually(store, { try $0.accountQuotas() }) { $0.first { $0.reporter == .codex }?.windows.first?.used == 0.4 }
        #expect(again.count == 4 && Set(again.map(\.id)) == Set(first.map(\.id)))
    }

    /// Claude Code 的套餐由查登录状态那次带，读数由回答带（不完整的观测）：两样各写各的，谁也不抹掉谁
    @Test func 回答带回的读数不抹掉套餐_套餐变了写得进去() async throws {
        let app = TestApp()
        let services = app.services!, store = services.store
        let changes = services.bridge.changes()
        services.follow(reporting: { .syncUnavailable(String(describing: $0)) }) { try await services.consumeSessionChanges(changes) }
        services.connectAgents([.claudeCode])
        let account = try #require(AgentKind.claudeCode.quotaAccount), provider = try #require(AgentKind.claudeCode.modelProvider)
        // 发起时刻早于已存那条的报告不写（库里按毫秒记），三条各差一秒
        let start = Date.now.addingTimeInterval(-3)
        func signedIn(_ plan: String, after seconds: TimeInterval) -> QuotaReport {
            QuotaReport(provider: provider, windows: [], complete: false, account: account, status: .unobserved,
                details: QuotaDetails(kind: "usage", plan: plan), requestedAt: start.addingTimeInterval(seconds))
        }
        let week = QuotaWindow(seconds: QuotaWindow.week, used: 0.22, resetsAt: .now.addingTimeInterval(86_400))

        services.bridge.emit(.quota(signedIn("Pro", after: 0)))
        services.bridge.emit(.quota(QuotaReport(provider: provider, windows: [week], complete: false, account: account, requestedAt: start.addingTimeInterval(1))))
        let read = try await eventually(store, { try $0.accountQuotas().first }) { $0?.windows.first?.used == 0.22 }
        #expect(read?.details?.plan == "Pro")

        services.bridge.emit(.quota(signedIn("Max 20x", after: 2)))
        let upgraded = try await eventually(store, { try $0.accountQuotas().first }) { $0?.details?.plan == "Max 20x" }
        #expect(upgraded?.status == .observed && upgraded?.windows.first?.used == 0.22)
    }

    /// 一家断开，它报的行删掉，别家的留着；断开后才到的它的报告不再写回来
    @Test func 断开一家删掉它报的额度_别家的照留() async throws {
        let app = TestApp()
        let services = app.services!, store = services.store
        let changes = services.bridge.changes()
        services.follow(reporting: { .syncUnavailable(String(describing: $0)) }) { try await services.consumeSessionChanges(changes) }
        services.connectAgents([.pi, .codex, .agy])
        let week = QuotaWindow(seconds: QuotaWindow.week, used: 0.3, resetsAt: .now.addingTimeInterval(86_400))
        func report(_ agent: AgentKind) -> QuotaReport {
            QuotaReport(provider: agent.modelProvider!, windows: [week], complete: true, account: agent.quotaAccount!, requestedAt: .now)
        }
        try await store.recordQuota(report(.codex), host: services.hostID)
        try await store.recordQuota(report(.agy), host: services.hostID)
        try await store.recordQuota(QuotaReport(provider: "anthropic", windows: [week], complete: true, account: ModelAccount(kind: .oauth, scope: "account-a"), requestedAt: .now), host: services.hostID)

        services.disconnectAgent(.codex)
        let left = try await eventually(store, { try $0.accountQuotas().map(\.reporter) }) { !$0.contains(.codex) }
        #expect(Set(left) == [.agy, .pi])
        services.bridge.emit(.quota(report(.codex)))
        services.bridge.emit(.quota(QuotaReport(provider: "anthropic", windows: [week], complete: true, account: ModelAccount(kind: .oauth, scope: "account-b"), requestedAt: .now)))
        _ = try await eventually(store, { try $0.accountQuotas().count }) { $0 == 3 }
        #expect(try await store.accountQuotas().filter { $0.reporter == .codex }.isEmpty, "断开后到的 Codex 报告不写回")

        services.disconnectAgent(.pi)
        let rest = try await eventually(store, { try $0.accountQuotas().map(\.reporter) }) { !$0.contains(.pi) }
        #expect(rest == [.agy])
    }
}
#endif
