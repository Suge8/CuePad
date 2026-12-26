#if DEBUG
import CueStore
import Foundation

/// `-CuePadSession refund`：一条会话照点名叫了 Codex 两次，头一次交回了结论，第二次正在看。
extension DebugScene {
    static func helpersIfAsked(_ store: CueStore, project: UUID?) async throws {
        guard args.session?.hasPrefix("refund") == true else { return }
        let recorder = demoRecorder(store), now = Date.now
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let target = SendTarget(kind: .piSession, name: "refund", ref: "refund")
        let first = String(localized: "加一个退款功能，写完让 @Codex 看一遍", table: "Demo"), second = String(localized: "负数那条改了，让 @Codex 再看看", table: "Demo")
        try await recorder.update(
            sessionID: "refund", state: .tool, title: "refund", directory: "CuePad", projectID: project,
            times: SessionTimes(stateSince: ago(1.4), busySince: ago(3)), turnStartedAt: ago(3), hosted: true, modelState: demoModels(for: .claudeCode),
            context: ContextUsage(tokens: 42_000, window: 200_000, compactAt: 180_000), agent: .claudeCode)
        try await store.bindSession("refund", to: try await store.createTask(String(localized: "加上退款功能", table: "Demo"), in: project ?? Project.defaultID).id)
        let one = try await store.requestDelivery(first, to: target, on: "demo-mac").id, two = try await store.requestDelivery(second, to: target, on: "demo-mac").id
        let look = String(localized: "看 pay/refund.ts 里新加的 refund()，最担心金额和重复提交，只看不改", table: "Demo")
        let again = String(localized: "负数金额已在入口拦下，再看一遍 refund()，还有没有漏的", table: "Demo")
        let found = String(localized: "退款金额填负数会反向给对方打款。另外连点两次会退两笔：`refund()` 没有按订单去重。", table: "Demo")
        let opening = try await store.call(.codex, saying: look, ticket: one)
        try await store.seedLanded([one, opening.id], said: ago(9))
        try await recorder.update(
            sessionID: "refund-codex", state: .settled, title: look, directory: "CuePad", projectID: project, times: SessionTimes(stateSince: ago(7), busySince: nil), turnStartedAt: ago(9),
            turnOpener: TurnOpener(delivery: opening.id, cue: false), launchToken: opening.launch?.token, hosted: true, modelState: demoModels(for: .codex), agent: .codex)
        try await writeChat("refund-codex", [ChatTurn(you: look, pi: found, tools: nil, asked: ago(9), answered: ago(7), delivery: opening.id)], store: store)
        let asking = try await store.call(.codex, saying: again, ticket: two)
        try await store.seedLanded([two, asking.id], said: ago(1.3))
        try await recorder.update(
            sessionID: "refund-codex", state: .thinking, times: SessionTimes(stateSince: ago(1.3), busySince: ago(1.3)), turnStartedAt: ago(1.3),
            turnOpener: TurnOpener(delivery: asking.id, cue: false))
        try await writeChat("refund-codex", [
            ChatTurn(you: look, pi: found, tools: nil, asked: ago(9), answered: ago(7), delivery: opening.id),
            ChatTurn(you: again, pi: nil, tools: nil, asked: ago(1.3), answered: now, delivery: asking.id),
        ], store: store)
        try await writeChat("refund", [
            ChatTurn(
                you: first, pi: String(localized: "退款做好了。Codex 看过，指出两处，我都核实了：\n\n- **负数金额**会反向打款，已在入口拦下\n- **连点两次**会退两笔，你要按订单去重，还是按支付单去重？", table: "Demo"),
                tools: .init(steps: 3, items: [
                    .init(kind: .read, target: "pay/orders.ts"), .init(kind: .edit, target: "pay/refund.ts", added: 46), .init(kind: .edit, target: "pay/refund.test.ts", added: 31),
                ]), asked: ago(12), answered: ago(6), delivery: one),
            ChatTurn(you: second, pi: nil, tools: .init(steps: 1, items: [.init(kind: .edit, target: "pay/refund.ts", added: 4, removed: 1)]), asked: ago(3), answered: now, delivery: two),
        ], store: store)
    }
}
#endif
