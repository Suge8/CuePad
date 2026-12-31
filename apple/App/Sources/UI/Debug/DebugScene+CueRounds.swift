#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    static func step(
        _ kind: ChatMessage.Tools.Kind, _ target: String, _ task: Card? = nil, session: String? = nil, note: String? = nil
    ) -> ChatMessage.Tools.Item {
        .init(
            kind: kind, target: target, task: task?.id, name: task?.heading ?? session,
            session: session.map(SessionState.recordID(sessionID:)), note: note)
    }
    static func process(_ items: ChatMessage.Tools.Item...) -> ChatMessage.Tools {
        var tools = ChatMessage.Tools()
        for item in items { tools.record(item) }
        return tools
    }
    static func stirred(_ kind: CueChange.Kind, _ session: String) -> CueWake { .sessionActivity([CueStir(kind: kind, session: session)]) }

    static func seedPresence(
        _ presence: String?, store: CueStore, order: Card?, panel: Card?, importing: Card?, context: CueContext,
        you: (String) async throws -> Void
    ) async throws {
        switch presence {
        case "answered":
            try await you(String(localized: "顺便看看登录回调那个超时", table: "Demo"))
            let login = try await store.createTask(String(localized: "登录回调超时", table: "Demo"), in: order?.projectID ?? Project.defaultID)
            _ = try await store.recordCueRound(nil, startedAt: .now, answersYou: true, tools: process(
                step(.read, String(localized: "看板", table: "Demo")), step(.add, String(localized: "建任务「登录回调超时」", table: "Demo"), login), step(.start, String(localized: "开工「登录回调超时」", table: "Demo"), login),
                step(.talk, String(localized: "对「登录回调超时」说：先复现回调等 token 刷新时一直挂着", table: "Demo"), login),
                step(.talk, String(localized: "对「发言轮次乱序」说：先停一下，等登录回调修好再部署", table: "Demo"), order),
                step(.read, String(localized: "看「README 截图」的近况", table: "Demo"), panel), step(.done, String(localized: "做完「README 截图」", table: "Demo"), panel),
                step(.stop, String(localized: "停下「billing」", table: "Demo"), session: "billing"), step(.read, String(localized: "看「导入旧数据」的近况", table: "Demo"), importing)))
            _ = try await store.addCueMessage(.cue, text: String(localized: "好，我先让 auth 会话复现一下。", table: "Demo"))
            _ = try await store.addCueMessage(.cue, text: String(localized: "复现了：回调里等 token 刷新时没设超时，网络慢时会一直挂着。改成 10 秒超时、超时后回登录页重新授权，测试在跑。", table: "Demo"))
        case "remembered":
            try await you(String(localized: "以后截图别拿占位的凑。登录回调那个超时也顺便看看", table: "Demo"))
            let line = try await store.noteCueLine(
                String(localized: "截图用真实数据，不拿占位的凑", table: "Demo"), said: String(localized: "以后截图别拿占位的凑", table: "Demo"), source: .you)
            let login = try await store.createTask(String(localized: "登录回调超时", table: "Demo"), in: order?.projectID ?? Project.defaultID)
            _ = try await store.recordCueRound(nil, startedAt: .now, answersYou: true, tools: process(
                .init(kind: .other, target: line.text, name: line.text, memory: line.id),
                step(.add, String(localized: "建任务「登录回调超时」", table: "Demo"), login), step(.start, String(localized: "开工「登录回调超时」", table: "Demo"), login)))
            _ = try await store.addCueMessage(.cue, text: String(localized: "好，我先让 auth 会话复现一下。", table: "Demo"))
        case "relayed":
            _ = try await store.tellCue(String(localized: "补丁合进主干了，投送队列的数据在 docs/queue.md", table: "Demo"), from: "cuepad", asking: false)
            try await store.recordCueRound(nil, startedAt: .now, answersYou: false, tools: process(
                step(.talk, String(localized: "对 docs 说：补丁合了，数据在 docs/queue.md，接着填", table: "Demo"), session: "docs")), wake: stirred(.told, "cuepad"))
            _ = try await store.speak(String(localized: "补丁合了，数据在 docs/queue.md，接着填", table: "Demo"), to: "docs", host: "", cue: true)
            try await store.mark(.cueRead)
        case "thinking":
            try await you(String(localized: "顺便看看登录回调那个超时", table: "Demo"))
            try await store.setDemoCueState(.thinking, context: context)
        case "tool":
            try await you(String(localized: "顺便看看登录回调那个超时", table: "Demo"))
            let login = try await store.createTask(String(localized: "登录回调超时", table: "Demo"), in: order?.projectID ?? Project.defaultID)
            let row = try await store.recordCueRound(nil, startedAt: .now, answersYou: true, tools: process(
                step(.read, String(localized: "看板", table: "Demo")), step(.search, String(localized: "登录回调 超时", table: "Demo")), step(.add, String(localized: "建任务「登录回调超时」", table: "Demo"), login), step(.start, String(localized: "开工「登录回调超时」", table: "Demo"), login),
                step(.read, String(localized: "看「导入旧数据」的近况", table: "Demo"), importing), step(.leave, String(localized: "「notes」留给你回", table: "Demo"), session: "notes")))
            try await store.setDemoCueState(.tool, step: .init(kind: .talk, name: login.heading, task: login.id), round: row, context: context)
        case "woke":
            let row = try await store.recordCueRound(nil, startedAt: .now, answersYou: false, tools: process(
                step(.read, String(localized: "看「发言轮次乱序」的近况", table: "Demo"), order), step(.talk, String(localized: "对「发言轮次乱序」说：重连用例补完把测试全跑一遍", table: "Demo"), order),
                step(.edit, String(localized: "改「导入旧数据」", table: "Demo"), importing), step(.read, String(localized: "看「导入旧数据」的近况", table: "Demo"), importing),
                step(.done, String(localized: "做完「README 截图」", table: "Demo"), panel),
                step(.leave, String(localized: "「notes」留给你回", table: "Demo"), session: "notes")), wake: stirred(.settled, "atlas"))
            try await store.setDemoCueState(.tool, step: .init(kind: .stop, name: "billing", session: SessionState.recordID(sessionID: "billing")), round: row, context: context)
        case "sending":
            _ = try await store.addCueMessage(.you, text: String(localized: "顺便看看登录回调那个超时", table: "Demo"))
        case "clear":
            for session in ["atlas", "billing", "deploy", "homepage", "notes", "notes-edit", "rename"] { try await demoRecorder(store).end(sessionID: session) }
        case "away":
            try await you(goingAway)
            try await seedAway(store)
        case "asleep":
            try await store.seedAgeCueMessages(by: 480)
            _ = try await store.addCueMessage(.you, text: String(localized: "顺便看看登录回调那个超时", table: "Demo"))
            try await store.seedAgeCueMessages(by: 120)
        case "patrol":
            try await store.seedAgeCueMessages(by: 30 * 3600)
            let stops: [(Double, String?)] = [
                (29, "atlas"), (28.4, "billing"), (28.1, "billing"), (27.6, "atlas"), (25, "atlas"), (21, nil), (17.5, "billing"), (16.9, "billing"),
                (16.2, "billing"), (14, "billing"), (9.5, "billing"), (9.1, "billing"), (3.2, "billing"), (2.8, "billing"), (0.4, nil),
            ]
            for (hours, session) in stops {
                let tools = session.map { process(step(.leave, String(localized: "「billing」留给你回", table: "Demo"), session: $0)) }
                    ?? process(step(.read, String(localized: "看板", table: "Demo")))
                _ = try await store.recordCueRound(
                    nil, startedAt: Date.now.addingTimeInterval(-hours * 3600), answersYou: false, tools: tools,
                    wake: session.map { stirred(.settled, $0) } ?? .idle)
            }
        default: break
        }
    }
}
#endif
