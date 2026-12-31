import CueStore
import SwiftUI

extension Workspace {
    @discardableResult
    func speak(
        to listener: Listener, from box: Binding<ComposerDraft>, keeping: (ComposerDraft) -> ComposerDraft = { _ in ComposerDraft() },
        saying: Dotted? = nil, as id: UUID = UUID(), answering: Answering? = nil, content: @escaping (ComposerDraft) async throws -> String
    ) -> Task<Void, Never> {
        let taken = box.wrappedValue
        let kept = keeping(taken)
        let claim = claimImports(taken.withImports(notIn: kept))
        box.wrappedValue = kept
        if let saying { say(saying) }
        return write(
            to: listener, as: id, answering: answering, said: taken.stored, taking: { await claim.settled() }, content: content,
            restore: { sent in box.wrappedValue = sent.followed(by: box.wrappedValue, keeping: kept) })
    }

    /// 他看着的那一问，连同在卡上选好的（`picks`）；会话问的已经换了，这句不发、退回框里，仍算答那一问的（`DraftAnswer`），回复框自己看得出对不上。
    struct Answering: Equatable {
        let question: Question
        var picks: [String] = []
        /// 点了选项就答的：框里写着的字不带，问的已经换了就作罢、不写进框里（他点的是当时那一问的钮）
        var tapped = false
    }

    @discardableResult
    func reply(
        to session: SessionAddress, commands: [SlashCommand], from box: Binding<ComposerDraft>, accepting kinds: ComposerKinds,
        mode: DeliveryMode = .send, card: UUID? = nil, saying: Dotted? = nil, as id: UUID = UUID()
    ) -> Task<Void, Never> {
        if let line = Slash.line(of: box.wrappedValue.accepting(kinds), in: commands, agent: session.agent) {
            return speak(to: .session(session, mode: .command, card: card), from: box, keeping: { ComposerDraft(notes: $0.notes) }, saying: saying) { _ in line }
        }
        return speak(to: .session(session, mode: mode, card: card), from: box, saying: saying, as: id) { [store = services.store] draft in
            let draft = draft.accepting(kinds), said = Slash.said(draft, in: commands, agent: session.agent) ?? draft.stored
            // 早已清掉的没有，照样只说名字
            let works = ReplyNote.works(draft.notes).compactMap(\.preview), kept = try await store.previews(works)
            return ([said] + AgentNote.showing(works.compactMap { kept[$0] })).joined(separator: "\n")
        }
    }

    /// 只带选好的与写给这一问的字（`ComposerDraft.speaks`），别的都留在框里。
    @discardableResult
    func answer(_ session: SessionAddress, _ answering: Answering, from box: Binding<ComposerDraft>) -> Task<Void, Never> {
        let worded = !answering.tapped && box.wrappedValue.speaks(to: answering.question)
        return speak(to: .session(session, mode: .send), from: box, keeping: { draft in
            var kept = draft
            kept.answer.picked = nil
            if worded { (kept.text, kept.answer.prompt) = ("", nil) }
            return kept
        }, answering: answering) {
            worded ? $0.text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
    }

    func quote(_ preview: PreviewItem, in entry: UUID, of session: UUID) {
        services.settings.quote(preview, in: entry, for: session)
        replyFocus = session
    }

    @discardableResult
    func speak(_ stored: String, to listener: Listener, saying: Dotted? = nil) -> Task<Void, Never> {
        if let saying { say(saying) }
        return write(stored, to: listener) {}
    }

    /// 收走旧的、再写新的。按下当场旧的那颗就变回在途（`Launching.drops`）；收不走（已经送到了）的照旧摆着
    @discardableResult
    func resend(_ said: Said, restoringInto box: Binding<ComposerDraft>) -> Task<Void, Never> {
        write(said.content, to: said.listener, replacing: said) { box.wrappedValue.append(stored: said.text) }
    }

    func remove(_ said: Said) {
        let services = services
        attempt { try await services.withdraw(said) }
    }

    private func write(_ stored: String, to listener: Listener, replacing old: Said? = nil, restore: @escaping () -> Void) -> Task<Void, Never> {
        write(to: listener, as: UUID(), answering: nil, said: stored, replacing: old, taking: { ComposerDraft() }, content: { _ in stored }, restore: { _ in restore() })
    }

    private func write(
        to listener: Listener, as id: UUID, answering: Answering?, said: String, replacing old: Said? = nil, taking: @escaping () async -> ComposerDraft,
        content: @escaping (ComposerDraft) async throws -> String, restore: @escaping (ComposerDraft) -> Void
    ) -> Task<Void, Never> {
        let services = services
        if listener == .cue { cue.spokenTo() }
        if listener.says { launching.begin(id, to: listener.orderKey, answering: answering, said: answering == nil ? AgentNote.removed(from: said) : nil, replacing: old?.id) }
        return services.sendOrder.enqueue(listener.orderKey) { [self] in
            let sent = await taking()
            var clear = old == nil
            do {
                if let old {
                    try await services.withdraw(old)
                    clear = true
                }
                try await services.recordSpeech(content(sent), to: listener, as: id, answering: answering?.question.promptID, picks: answering?.picks ?? [])
                if listener.says { releaseWhenGone(id) }
                #if os(iOS)
                await services.alerts?.askForReply()
                #endif
            } catch {
                let moved = if case CueStoreError.questionChanged = error { answering != nil } else { false }
                if clear, !(moved && answering?.tapped == true) { restore(sent) }
                launching.undo(id)
                if !moved { fail(error) }
            }
        }
    }

}

extension Workspace {
    private func releaseWhenGone(_ id: UUID) {
        let store = services.store, launching = launching
        services.follow { [weak self] in
            let gone = Task { @MainActor in
                do {
                    for try await held in store.observe({ try $0.holdsSpeech(id) }) where !held { break }
                } catch where !Task.isCancelled {
                    self?.fail(error)
                } catch {}
                launching.release(id)
            }
            await withTaskCancellationHandler {
                for await pending in Observations({ launching.holds(id) }) where !pending { break }
            } onCancel: {
                gone.cancel()
            }
            gone.cancel()
            await gone.value
        }
    }
}

extension Listener {
    fileprivate var says: Bool {
        switch self {
        case .cue: true
        case .session(_, _, let mode, _): mode == .send
        }
    }

    var orderKey: SendingTarget {
        switch self {
        case .cue: .cue
        case .session(let target, let host, _, _): SendingTarget(host: host, target: target)
        }
    }
}

extension ComposerDraft {
    func withImports(notIn kept: ComposerDraft) -> ComposerDraft {
        var draft = self
        draft.importing.removeAll { kept.importing.contains($0) }
        return draft
    }

    /// 没发出去的退回框里，接上他这期间写的、选的。`kept` 是按下发送时没带走、留在框里的。
    func followed(by later: ComposerDraft, keeping kept: ComposerDraft) -> ComposerDraft {
        var merged = self
        if wordless || !kept.wordless {
            (merged.text, merged.answer.prompt) = (later.text, later.answer.prompt)
        } else if !later.wordless {
            merged.text += "\n\n" + later.text
        }
        merged.files += later.files.filter { !files.contains($0) }
        merged.attachments += later.attachments.filter { outbox in !attachments.contains { $0.card == outbox.card && $0.content == outbox.content } }
        merged.notes += later.notes.filter { note in !notes.contains { $0.id == note.id } }
        merged.importing = later.importing
        if let since = later.answer.picked {
            merged.answer.picked = since
            if let mine = answer.picked, mine.prompt != since.prompt { merged.writeOut(mine) }
        }
        return merged
    }
}
