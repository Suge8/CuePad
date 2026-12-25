#if os(macOS)
import CueBridge
import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries, .pinnedPi)
struct ChatGPTTests {
    private func rig(oauth: Bool = true) async throws -> HistoryRulesTests.Rig {
        try await HistoryRulesTests.Rig(providerFixture: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/chatgpt.ts"), oauth: oauth)
    }

    @Test(arguments: [true, false]) func 登录路线决定套餐或API计费_不借Codex额度(oauth: Bool) async throws {
        let rig = try await rig(oauth: oauth)
        defer { rig.shutdown() }
        try await rig.store.recordQuota(QuotaReport(provider: "openai-codex", windows: [
            QuotaWindow(seconds: 604_800, used: 0.91, resetsAt: .now.addingTimeInterval(3600)),
        ], complete: true, account: ModelAccount(kind: .oauth, scope: "another-codex-authorization")), host: TestApp.hostID)
        let id = try await rig.host.open(in: rig.cwd, launchToken: "quota", name: nil, model: nil, thinking: nil)
        let records = try await eventually(rig.store, { try $0.allSessionStates() }) { $0.first?.model != nil }
        let model = try #require(records.first?.model)
        if !oauth {
            // API 密钥可以指向任何地址：这个进程里第一次成功回复之前扩展不报它的额度状态
            let live = try #require(rig.bridge.session(id: id))
            Workspace(services: rig.services).send("normal", to: AgentTarget(session: live.sessionID))
            _ = try await eventually(rig.store, { try $0.allSessionStates().first }) { $0?.lastReply == "PARTIAL_REPLY" && $0?.state.known?.isWorking == false }
        }

        let failure = await rig.services.refreshQuota(.manual)

        let quotas = try await eventually(rig.store, { try $0.accountQuotas() }) { $0.contains { $0.provider == "openai" } }
        let shown = QuotaMeter(try #require(quotas.first { $0.provider == "openai" }), at: .now)
        #expect(shown.windows.isEmpty)
        #expect(!ModelLabel.title(model, quotas: quotas, at: .now).contains("%"))
        if oauth {
            #expect(model.account?.kind == .oauth)
            #expect(shown.usageURL?.absoluteString == "https://chatgpt.com/settings/usage")
            #expect(failure == nil)
        } else {
            #expect(model.account?.kind == .apiKey)
            #expect(shown.usageURL == nil)
        }
    }

    @Test(arguments: ["[[length]]", "[[quota]]", "[[403]]", "normal"])
    func 回答结果保留部分文字_截断不完成_限额能管理_权限不误报登录(prompt: String) async throws {
        let rig = try await rig()
        defer { rig.shutdown() }
        let id = try await rig.host.open(in: rig.cwd, launchToken: "reply", name: nil, model: nil, thinking: nil)
        let live = try #require(rig.bridge.session(id: id))
        let workspace = Workspace(services: rig.services)

        workspace.send(prompt, to: AgentTarget(session: live.sessionID))

        let messages = try await eventually(rig.store, { try $0.chatMessages(of: live.sessionID) }) { $0.contains { $0.text == "PARTIAL_REPLY" } }
        let state = try #require(try await eventually(rig.store, { try $0.allSessionStates().first }) {
            $0?.lastReply == "PARTIAL_REPLY" && $0?.state.known?.isWorking == false
        })
        #expect(state.lastReply == "PARTIAL_REPLY")
        let request = try #require(try await rig.store.deliveryRequests(toSession: live.sessionID).last)
        let delivery = try await rig.store.outcome(of: request)
        let digest = try await SessionDigest.read(SessionState.recordID(sessionID: live.sessionID), sessionID: live.sessionID, from: rig.store)
        let realtime = try #require(digest.hosted(rig.bridge.session(id: id), hostID: TestApp.hostID, project: nil).session)
        #expect(workspace.shownOnPage(realtime, delivery: nil).label == workspace.shownOnPage(state, delivery: nil).label)
        #expect(realtime.usageURL == state.usageURL)
        #expect(workspace.shownOnPage(state, delivery: delivery).status == workspace.shownOnPage(state, delivery: nil).status)
        #expect(workspace.shownOnPage(realtime, delivery: delivery).status == workspace.shownOnPage(state, delivery: nil).status)
        if prompt == "normal" {
            #expect(state.state == .known(.settled))
        } else {
            #expect(state.state == .known(.error))
        }
        if prompt == "[[length]]" {
            #expect(messages.contains { $0.notice == .truncated })
            let indexed = try #require(try await rig.store.indexedSession(live.sessionID))
            let history = try History.index(file: URL(filePath: indexed.path), agent: .pi, from: nil, files: rig.store.files)
            #expect(history.messages.contains { $0.notice == .truncated })
            #expect(history.messages.contains { $0.text == "PARTIAL_REPLY" })
        }
        if prompt == "[[quota]]" {
            #expect(workspace.shownOnPage(state, delivery: nil).label == "达到用量限制")
            #expect(state.usageURL?.absoluteString == "https://chatgpt.com/settings/usage")
        }
        if prompt == "[[403]]" {
            #expect(state.failure?.known == .other)
            #expect(state.usageURL == nil)
        }
    }
}
#endif
