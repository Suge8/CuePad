#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    /// `-CuePadFirstLook <秒>`：见 `DriveArgs.firstLook`。写的是启用与 Cue 回话时写进库的同几样（`enableCue`、`createTask`、`recordCueRound`），界面照真的读。
    static func firstLookIfAsked(_ store: CueStore) async {
        let delay = args.driveOpts.firstLook
        guard delay > 0 else { return }
        let host = "debug-mac"
        await running("第一次打开") {
            try await store.recordMacPresence(host: host) { true }
            await Task.wait(for: .seconds(delay))
            try await store.enableCue(on: host, moving: false)
            await Task.wait(for: .seconds(4))
            let name = String(localized: "首页标题改短", table: "Demo")
            let said = try await store.addCueMessage(.you, text: String(localized: "首页的标题太长了，改短一点", table: "Demo"))
            await Task.wait(for: .seconds(0.8))
            let startedAt = Date.now
            try await store.markCueMessagesDelivered([said.id], at: startedAt)
            try await store.setDemoCueState(.thinking)
            await Task.wait(for: .seconds(1.5))
            let task = try await store.createTask(name, in: Project.defaultID)
            var tools = ChatMessage.Tools()
            tools.record(.init(kind: .add, target: String(localized: "建任务「首页标题改短」", table: "Demo"), task: task.id, name: name))
            _ = try await store.recordCueRound(nil, startedAt: startedAt, answersYou: true, tools: tools)
            await Task.wait(for: .seconds(1))
            _ = try await store.addCueMessage(.cue, text: String(localized: "记下了，排在待办里。要现在开工就说一声。", table: "Demo"), task: task.id, answeredRequests: [said.id])
            try await store.setDemoCueState(.settled)
        }
    }
}
#endif
