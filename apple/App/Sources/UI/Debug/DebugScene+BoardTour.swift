#if DEBUG
import CueStore
import Foundation

/// 手机上要起飞、落地都在屏内时不配 `-CuePadBusyBoard`：第一张在待办那一行的头上，推进中卡少、新来的那张落在第一屏。
extension DebugScene {
    static func boardTourIfAsked(_ store: CueStore) async {
        guard args.driveOpts.boardTour else { return }
        await running("看板导览") { try await boardTour(store) }
    }

    static func stepTourIfAsked(_ store: CueStore) async {
        guard args.driveOpts.stepTour else { return }
        await running("两步并行") { try await stepTour(store) }
    }

    /// 一件任务的第二步隔一会儿起一条会话、又结束：会话条上那一行长成一组、收回一行。会话起来前先绑上那一步（同 CuePad 开新会话做一步时）。
    private static func stepTour(_ store: CueStore) async throws {
        guard let flow = try await store.projects().first(where: { $0.name == "Flow" }),
              let task = try await store.tasks(in: flow.id, .inProgress, .todo).first(where: { $0.body.hasPrefix(String(localized: "画布缩放锚点跟随指针", table: "Demo")) })
        else { return }
        let steps = try await store.tasks(in: flow.id, .inProgress, .todo).filter { $0.parentID == task.id }
        func step(_ title: String) async throws -> Card {
            if let made = steps.first(where: { $0.body == title }) { return made }
            return try await store.createTask(title, under: task.id)
        }
        let anchor = try await step(String(localized: "按指针位置算缩放锚点", table: "Demo"))
        let pinch = try await step(String(localized: "补触控板捏合的用例", table: "Demo"))
        let recorder = demoRecorder(store)
        _ = try await recorder.update(sessionID: "canvas", state: .tool, detail: "bash · pnpm test -- zoom", title: "canvas", directory: "flow", projectID: flow.id)
        try await store.linkCard(anchor.id, toSession: "canvas")
        func pause() async { await Task.wait(for: .seconds(2.5)) }
        while !Task.isCancelled {
            await pause()
            try await store.linkCard(pinch.id, toSession: "pinch")
            _ = try await recorder.update(sessionID: "pinch", state: .thinking, title: "pinch", directory: "flow", projectID: flow.id)
            await pause()
            try await recorder.end(sessionID: "pinch")
        }
    }

    private static func boardTour(_ store: CueStore) async throws {
        guard let task = try await TaskBoard.read(from: store).todo.first?.task else { return }
        let recorder = demoRecorder(store)
        func pause() async { await Task.wait(for: .seconds(2.5)) }
        if let last = try await store.projects().last(where: { !$0.isPinned && !$0.isDefault }) {
            await pause()
            _ = try await recorder.update(sessionID: "tour-talk", state: .thinking, title: "talk", projectID: last.id, turnStartedAt: .now)
        }
        for project in try await store.projects().reversed().filter({ !$0.isPinned }) {
            guard let started = try await store.tasks(in: project.id, .todo).first(where: { $0.parentID == nil && $0.id != task.id }) else { continue }
            await pause()
            _ = try await recorder.update(sessionID: "tour-start", state: .thinking, title: started.heading, projectID: project.id, turnStartedAt: .now)
            try await store.linkCard(started.id, toSession: "tour-start")
            break
        }
        func session(_ state: WorkState) async throws {
            _ = try await recorder.update(sessionID: "renew", state: state, title: "renew", directory: "renew")
        }
        while !Task.isCancelled {
            await pause()
            try await session(.thinking)
            try await store.linkCard(task.id, toSession: "renew")
            await pause()
            try await session(.waitingForUser)
            await pause()
            try await store.setStatus(task.id, .done)
            try await session(.ended)
            if let middle = try await TaskBoard.read(from: store).todo.dropFirst().first?.task {
                await pause()
                try await store.archive(middle.id)
                await pause()
                try await store.unarchive(middle.id)
            }
            await pause()
            try await store.archive(task.id)
            await pause()
            try await store.returnToTodo(task.id, to: .top(project: task.projectID), after: nil)
        }
    }
}
#endif
