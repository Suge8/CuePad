import CueStore
import Foundation
import SwiftUI

extension Workspace {
    func followCue() async {
        await cue.follow(services)
    }

    @discardableResult
    func sayToCue(from box: Binding<ComposerDraft>, as id: UUID = UUID()) -> Task<Void, Never>? {
        guard cue.canHear else { return note(from: box) }
        return speak(to: .cue, from: box, as: id) { $0.stored }
    }

    @discardableResult
    func note(from box: Binding<ComposerDraft>, asTask: Bool = false, in project: UUID = Project.defaultID) -> Task<Void, Never>? {
        let taken = box.wrappedValue
        guard !taken.isEmpty(accepting: .files) else { return nil }
        let claim = claimImports(taken)
        box.wrappedValue = ComposerDraft()
        return Task {
            let taken = await claim.settled()
            let note = CaptureDraft(text: taken.text, files: taken.files)
            guard !note.isEmpty else { return }
            do {
                try await note.save(in: project, asTask: asTask, workspace: self)
            } catch {
                box.wrappedValue = taken.followed(by: box.wrappedValue, keeping: ComposerDraft())
                fail(error)
            }
        }
    }

    func noteCueLine(_ text: String, schedule: ScheduleDraft) async throws {
        try await services.store.noteCueLine(text, source: .you, remindAt: schedule.next(), repeats: schedule.repeats)
    }

    func rescheduleCueLine(_ id: UUID, _ draft: ScheduleDraft) {
        let at = draft.next(), repeats = draft.repeats
        writeCueLine(id) { try await $0.rescheduleCueLine(id, at: at, repeats: repeats) }
    }

    /// 改一条就是换一条：旧的忘掉、新的算他刚说的，一次写完。号变了，值班的 Cue 随即换班、按新的来（`CueKeeper.outworn`）。
    /// 改着的时候旧的已经没了（Cue 换掉、别的设备忘掉），新的照记。
    func rewriteCueLine(_ line: CueMemoryLine, as new: CueMemoryLine) async throws {
        let store = services.store, kept = try await store.cueLine(line.id)?.deletedAt == nil
        let noted = try await store.noteCueLine(new.text, source: .you, pinned: new.pinned, replacing: kept ? [line.id] : [])
        undoable("改记忆") { try await store.restoreCueLines(kept ? [line.id] : [], forgetting: noted.id) }
    }

    func forgetMemory(_ id: UUID) {
        let store = services.store
        attempt {
            try await store.forgetCueLine(id)
            self.say("已忘掉", action: .undo("忘掉记忆") { try await store.restoreCueLines([id]) })
        }
    }

    func forgetCueLine(_ id: UUID) { writeCueLine(id) { try await $0.forgetCueLine(id) } }

    func pinCueLine(_ id: UUID, _ pinned: Bool) { writeCueLine(id) { try await $0.pinCueLine(id, pinned) } }

    private func writeCueLine(_ id: UUID, _ write: @escaping @Sendable (CueStore) async throws -> Void) {
        let store = services.store
        attempt { try await write(store) }
    }
}
