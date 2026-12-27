import CueStore
import Foundation
import Observation
import SwiftUI

extension Workspace {
    func createCard(body: String = "", in project: UUID) async throws -> Card {
        let card = try await services.store.createCard(in: project, body: body, ifProjectMissing: .useDefault)
        return await created(card, requested: project)
    }

    func createTask(_ body: String, in project: UUID) async throws -> Card {
        let card = try await services.store.createTask(body, in: project, ifProjectMissing: .useDefault)
        return await created(card, requested: project)
    }

    private func created(_ card: Card, requested project: UUID) async -> Card {
        if card.projectID != project {
            await reconcileCurrentProject()
            say("原项目已不存在或在回收站，已放到默认项目", tone: .failure)
        }
        return card
    }

    func complete(_ id: UUID) async throws {
        let store = services.store, stage = services.stage
        stage.press(id, .done)
        let undo: Undo?, stays: Bool
        do { (_, undo, stays) = try await store.completing(id) } catch { stage.drop(id); throw error }
        // 没有可撤的就是这一下没做成什么：别处已经做完了
        guard let undo else { return stage.drop(id) }
        stage.land(.done) { (try? await store.card(id))?.status == .done }
        // 光、声、触感按下时都给过了，提示不另响
        let done: LocalizedStringResource = stays ? "已完成，会话还在用，没有休眠" : "已完成"
        #if os(macOS)
        undoable("完成", undo)
        say(done, action: NoticeAction(title: String(localized: "归档")) { try await $0.archive(id) }, quiet: true)
        #else
        // 触屏没有 ⌘Z：点错了在提示上撤
        say(done, action: .undo("完成", undo), quiet: true)
        #endif
    }

    func confirmComplete(
        _ task: UUID?, subtasks: TaskProgress?, busy: SessionState?, anchored: Bool = true,
        then proceed: @escaping @MainActor (Workspace) async throws -> Void
    ) async throws {
        var sleeps = true
        if let task, let busy { sleeps = try await services.store.sessionsFreed(byCompleting: task).contains { $0.sessionID == busy.sessionID } }
        if let ask = CompletionAsk(subtasks: subtasks, busy: busy, sleeps: sleeps) {
            let claimer = anchored ? task.flatMap { completionClaims[$0]?.last } : nil
            return sessionAsk = .complete(ask, claimer: claimer, then: proceed)
        }
        try await proceed(self)
    }

    func confirmComplete(_ task: UUID, anchored: Bool = true, then proceed: (@MainActor (Workspace) async throws -> Void)? = nil) async throws {
        let store = services.store
        let subtasks = try await store.subtaskProgress(of: [task])[task]
        let busy = try await store.sessionsBound(to: task).first { pulse(of: SessionListItem(state: $0)).shown?.agentBusy == true }
        try await confirmComplete(task, subtasks: subtasks, busy: busy, anchored: anchored, then: proceed ?? { try await $0.complete(task) })
    }

    func reopen(_ id: UUID) async throws {
        services.stage.press(id, .reopened)
        do { try await services.store.setStatus(id, .todo) } catch { services.stage.drop(id); throw error }
    }

    func mergeIdea(_ idea: UUID, into task: UUID) async throws {
        let store = services.store
        let undo = try await store.merging(idea, into: task)
        leave(.card(idea))
        let title = try await store.card(task)?.title ?? ""
        say("已接到「\(title.textGlyphs)」的正文后面", action: .undo("合并", undo))
    }

    func newTask(fromIdea idea: UUID) async throws {
        let (task, undo) = try await services.store.spawning(idea)
        leave(.card(idea))
        say("已新建任务「\(task.title.textGlyphs)」", action: .undo("新建任务", undo))
    }

    func leaveEditing(_ id: UUID, flush: Autosave?) {
        let store = services.store
        attempt {
            do {
                try await flush?.flush()
            } catch {
                if let text = flush?.unsaved {
                    self.unsavedBodies[id] = UnsavedBody(text: text, base: try? await store.card(id)?.body)
                }
                throw error
            }
            try await store.dropIfBlank(id)
        }
    }

    /// 只知道是哪件任务时（Cue 页的时间线、等别的任务做完）：会话取看板上这张卡的那一个，同点看板一样进去。
    func enter(task id: UUID) {
        let store = services.store
        attempt {
            guard let card = try await store.card(id), card.deletedAt == nil else { return self.say("这件任务已删除", tone: .gone) }
            guard card.archivedAt == nil else { return self.say("这件任务已归档", tone: .gone) }
            self.enter(card, session: try await store.boardItems([card]).first?.session)
        }
    }

    func pressed(at point: CGPoint, count: Int) { press.record(point, count: count) }

    /// 点一件任务进它的现场：有会话进会话，还没有会话打开任务卡（在那里开工）。看板、列表、Cue 页的时间线都走这里。
    func enter(_ task: Card, session: SessionState?, in column: Column = .main) {
        guard let session else { return openTask(task) }
        openTask = nil
        openSession(session.id, sessionID: session.sessionID, in: column)
    }

    func openTask(_ card: Card) {
        let task = card.parentID ?? card.id, step = card.parentID == nil ? nil : card.id
        if openTask?.task == task {
            openTask?.step = step
            return
        }
        if let closed = closedTask, closed.task == task, PressPoint.reopens(closedAt: closed.at) { return closedTask = nil }
        #if os(iOS)
        let origin = TaskOrigin.pressed(card.id, at: press.point)
        #else
        let origin: SheetOrigin? = nil
        #endif
        openTask = TaskBubble.Request(task: task, step: step, source: press.source, origin: origin)
    }

    func setPinned(_ card: UUID, _ pinned: Bool) {
        let store = services.store
        attempt { self.undoable(pinned ? "置顶" : "取消置顶", try await store.pinning(card, pinned)) }
    }

    func move(_ id: UUID, to slot: CardSlot, after previous: UUID?) {
        let store = services.store
        attempt { self.undoable("移动", try await store.moving(id, to: slot, after: previous)) }
    }

    func archive(_ id: UUID) async throws {
        let store = services.store
        let change = try await store.archive(id)
        leave(.card(id))
        say("已归档", action: .undo("归档") { try await store.undo(change) })
    }

    func trash(_ id: UUID) async throws { try await trash([id]) }

    func trash(_ ids: [UUID]) async throws {
        if let busy = try await services.store.sessionsLosing(toTrash: ids).first {
            let claimer = ids.count == 1 ? completionClaims[ids[0]]?.last : nil
            return sessionAsk = .complete(.trash(busy), claimer: claimer) { try await $0.trashNow(ids) }
        }
        try await trashNow(ids)
    }

    private func trashNow(_ ids: [UUID]) async throws {
        let undo = try await services.store.trashing(ids)
        for id in ids { leave(.card(id)) }
        #if os(macOS)
        // 卡从墙上拿走时收不到鼠标移出：不再算停在它上面（⌘⌫ 删的是鼠标停着的那张）
        ids.forEach { presses.hover($0, inside: false) }
        #endif
        say(ids.count > 1 ? "已删除 \(ids.count) 条" : "已删除", action: .undo("删除", undo))
    }

    func archiveCompletedTasks() async throws {
        let count = try await services.store.archiveCompletedTasks(in: scopedProject)
        if count > 0 { say("已归档 \(count) 项任务") }
    }

    /// `says`：按下的那颗钮自己就地说了复制好了的，不再另出提示
    @discardableResult func copy(_ stored: String, says: Bool = true) -> Bool {
        do {
            try services.copy(stored)
            if says { say("已复制") }
            return true
        } catch {
            fail(error)
            return false
        }
    }
}

enum CompletionAsk: Equatable {
    case steps(TaskProgress)
    case agent(SessionState, sleeps: Bool)
    case trash(SessionState)

    init?(subtasks: TaskProgress?, busy: SessionState?, sleeps: Bool) {
        if let subtasks, TaskCopy.hasOpen(subtasks) {
            self = .steps(subtasks)
        } else if let busy {
            self = .agent(busy, sleeps: sleeps)
        } else {
            return nil
        }
    }
}
