import CueStore
import SwiftUI

/// 还没有对话的一件任务此刻什么样，一次读齐。
nonisolated struct TaskFacts: Sendable, Equatable {
    let card: Card
    let project: Project?
    /// 新开一条对话时，头一句由哪几张拼成
    let openers: [Card]
    let steps: [Card]
    /// 没经过对话就做完了的，与结论上挂着的图
    let finish: FinishedTask?
    let shots: [CueShown]
    let schedules: [CueScheduled]
    let options: HandOffTargets.Options
    /// 它的对话：发出去开成了，或在别处开了工
    let session: String?
    /// 开场的那句：在路上的那次开会话；会话开出来了、还没读到的也是
    let opening: DeliveryRequest?

    /// 交出去的是哪一张：分了几步的是手上那一步
    var leaf: UUID { openers[openers.count - 1].id }

    /// `here`：这台 Mac；手机上没有
    static func read(_ id: UUID, here: String?, from store: isolated CueStore) throws -> TaskFacts? {
        guard let card = try store.card(id), card.deletedAt == nil else { return nil }
        let leaf = try store.workingLeaf(of: id).id, openers = try store.openers(of: leaf, true), steps = try store.children(of: id).filter(\.isTask), ids = Set([id] + steps.map(\.id))
        let session = try store.talk(of: id)?.session, finish = try store.finish(of: card), shots = finish?.shots ?? []
        return TaskFacts(
            card: card, project: try store.project(card.projectID), openers: openers, steps: steps, finish: finish,
            shots: shots.shown(in: try store.previews(shots.map(\.preview))), schedules: try store.cueSchedules().filter { $0.line.task.map(ids.contains) == true }, options: try HandOffTargets.Options(leaf, here: here, in: store),
            session: session?.sessionID, opening: try store.unresolvedLaunches(for: leaf).first ?? session.flatMap { try store.opening(of: $0) })
    }
}

/// 一件任务还没有对话时的那一页：写好没发出去的一句，或没经过对话就做完了的。有了对话，同一页接着就是那条对话（`SessionPage`）。
@Observable final class TaskDraft {
    let task: UUID
    var facts: TaskFacts?
    var agents: MacAgents?
    /// 他挑的交给谁
    var target = HandOffTarget.planned
    /// 做完了的，「接着说」框里写的
    var reply = ComposerDraft()
    private(set) var editing: CardEditing?
    /// 是做完了的那一种。交出去之后不跟着变：等到有了对话，或没开成退回来
    private(set) var closed = false
    /// 底下那片天：整片、有了对话正沉下去（对话跟着露出来）、没了（这一页就只剩对话）
    enum Sky { case whole, sinking, gone }
    var sky = Sky.whole
    /// 输入框的上沿在窗口的哪；交出去之后停在那时的
    var brim: CGFloat?
    /// 按下那一刻说的，写进库之前水滴照它写
    @ObservationIgnored private var said = ""

    init(_ task: UUID) { self.task = task }

    func launching(in workspace: Workspace) -> SessionLaunching { workspace.sessionLaunching(.card(facts?.leaf ?? task)) }

    /// 交出去了、在等会话开出来。开成的那一刻「在路上」与「有了会话」分两路读到，两路都看，中间不退回来闪一下
    func away(in workspace: Workspace) -> Bool {
        let moment = workspace.services.speech
        return facts?.session != nil || launching(in: workspace).inFlight(at: moment)
            || facts?.opening.map { LaunchProgress(launch: $0.id, request: $0).phase(at: moment).inFlight } == true
    }

    /// 它那片天还盖着这一页。做完了的没有天
    var overcast: Bool { !closed && sky == .whole }

    /// 离了手的那句，挂在输入框上；有了对话由对话页接着摆，是同一颗（同一个编号）
    func drops(in workspace: Workspace) -> [SpokenDrop] {
        guard away(in: workspace), let facts, let id = launching(in: workspace).opening ?? facts.opening?.id else { return [] }
        guard let request = facts.opening, request.id == id else {
            return [SpokenDrop(id: id, text: said.isEmpty ? facts.card.handout : said, stage: .underway)]
        }
        return SpokenDrop(.request(request), at: workspace.services.speech).map { [$0] } ?? []
    }

    /// 交给哪条开着的会话；新开一条的没有
    var session: String? {
        switch target {
        case .planned: facts?.options.planned
        case .fresh: nil
        case .session(let id): id
        }
    }

    func choice(in workspace: Workspace) -> AgentModelChoice? {
        agents.flatMap { try? workspace.services.settings.launchChoice(on: $0, in: facts?.card.projectID) }
    }

    func sendable(in workspace: Workspace) -> Bool {
        guard let facts, facts.card.archivedAt == nil, !away(in: workspace), launching(in: workspace).canSubmit(at: workspace.services.speech) else { return false }
        let wordless = closed ? reply.isEmpty(accepting: [.files, .cards]) : editing?.text.allSatisfy(\.isWhitespace) != false
        return !wordless && (session != nil || choice(in: workspace) != nil)
    }

    /// 发出去：写着的先存进任务，再交给挑好的那个。交出去了，返回这句在库里的编号。
    func send(in workspace: Workspace) -> UUID? {
        guard sendable(in: workspace), let facts else { return nil }
        let store = workspace.services.store, words = reply, editing = editing, claim = workspace.claimImports(words)
        let handed = workspace.handOff(facts.leaf, to: session == nil ? .fresh : target) { [task, closed] in
            if closed { try await store.reopen(task, saying: await claim.settled().stored) } else { _ = try await editing?.flushed() }
        }
        guard handed != nil else { return nil }
        var openers = session == nil ? facts.openers : facts.openers.suffix(1)
        if closed {
            openers.append(openers.removeLast().adding(words.stored))
        } else if let editing, let own = openers.firstIndex(where: { $0.id == task }) {
            openers[own].body = editing.text
        }
        said = openers.opening
        reply = ComposerDraft()
        return launching(in: workspace).opening
    }

    fileprivate func settle(in workspace: Workspace) {
        guard let facts else { return }
        if !away(in: workspace) { closed = facts.finish != nil }
        if editing == nil, !closed { editing = CardEditing(facts.card, titled: true, workspace: workspace) }
    }

    fileprivate func leave(_ workspace: Workspace) {
        editing?.leave()
        editing = nil
        // 上面盖了别的页、预热时在看不见的地方建的那一份（`Prewarm`）拆掉，都不算他离开了这件
        if !workspace.shownRoutes.contains(.task(task)) { workspace.settleLaunch(.card(facts?.leaf ?? task)) }
    }
}

/// 替它读库、盯着有没有了对话。只在还没有对话时挂着。
struct TaskDraftReading: View {
    @Bindable var draft: TaskDraft
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    private struct Turn: Equatable {
        let facts: TaskFacts?
        let away: Bool
    }

    var body: some View {
        Color.clear
            .observing(services.store, id: draft.task, into: Binding(get: { draft.facts.map(Optional.some) }, set: { if let facts = $0 ?? nil { draft.facts = facts } }), onError: workspace.fail) {
                [task = draft.task, here = workspace.localHost] in try TaskFacts.read(task, here: here, from: $0)
            }
            .observingLaunchAgents(id: draft.facts?.options.host, into: $draft.agents, onError: workspace.fail) { [host = draft.facts?.options.host] _ in host }
            .onAppear { draft.settle(in: workspace) }
            .onChange(of: Turn(facts: draft.facts, away: draft.away(in: workspace))) { draft.settle(in: workspace) }
            .onChange(of: draft.facts?.session, initial: true) { _, session in if let session { workspace.begin(draft.task, as: session) } }
            .onDisappear { draft.leave(workspace) }
            .confirmsLaunchAgain(draft.launching(in: workspace))
    }
}
