#if DEBUG
import CueStore
import Foundation

/// 动静走一遍：三件事先后写进来，后来的亮一下；Cue 说了一句，不用你管的收成一行、等你的留在外面；你回了它，橙星闪过、变白、收进去。
extension DebugScene {
    static func cueNotesIfAsked(_ workspace: Workspace) async {
        guard args.cueOpts.notes else { return }
        await running("动静") { try await cueNotes(workspace) }
    }

    private static func cueNotes(_ workspace: Workspace) async throws {
        let store = workspace.services.store, recorder = demoRecorder(store), projects = try await store.projects()
        func pause(_ seconds: Double = 2) async throws { try await Task.sleep(for: .seconds(seconds)) }
        func task(_ title: String, in project: String, session: String) async throws -> Card {
            guard let home = projects.first(where: { $0.name == project }) else { throw Unmet("演示库里没有「\(project)」") }
            let task = try await store.createTask(title, in: home.id)
            try await recorder.update(sessionID: session, state: .thinking, title: session, projectID: home.id)
            try await store.bindSession(session, to: task.id)
            return task
        }
        func round(_ kind: ChatMessage.Tools.Kind, _ task: Card, session: String, note: String) async throws {
            try await store.recordCueRound(
                nil, startedAt: .now, answersYou: false, tools: process(step(kind, task.heading, task, note: note)), wake: stirred(.settled, session))
        }
        let link = try await task(String(localized: "房间链接过期后给提示", table: "Demo"), in: String(localized: "圆桌", table: "Demo"), session: "link")
        let echo = try await task(String(localized: "多人同时说话有回声", table: "Demo"), in: String(localized: "圆桌", table: "Demo"), session: "echo")
        let undo = try await task(String(localized: "连着拖拽只撤销一次", table: "Demo"), in: "Flow", session: "undo")
        _ = try await store.addCueMessage(.cue, text: String(localized: "三件都开工了，有进展写在下面。", table: "Demo"))
        workspace.stepChat(.latest, focused: .cue)
        try await pause()
        try await round(.talk, link, session: "link", note: String(localized: "提示做好了，在补英文", table: "Demo"))
        try await pause()
        try await round(.talk, echo, session: "echo", note: String(localized: "找到了：麦克风开了两路", table: "Demo"))
        try await pause()
        try await recorder.update(
            sessionID: "undo", state: .waitingForUser, question: Question(promptID: "undo", kind: .confirm, text: String(localized: "停手多久算一次拖拽？", table: "Demo")))
        try await round(.leave, undo, session: "undo", note: String(localized: "能合并了，停手多久算一次", table: "Demo"))
        try await pause()
        _ = try await store.addCueMessage(.cue, text: String(localized: "回声那件今晚能好。", table: "Demo"))
        try await pause(2.5)
        try await recorder.update(sessionID: "undo", state: .thinking)
    }
}
#endif
