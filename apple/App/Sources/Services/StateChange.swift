import CueStore
import Foundation

/// 一件事换了状态的那一下。唯一出处是共用的那次读取拿新旧两份一比（`SessionFeed.take`）：光、触感、提示、Cue 的反应都只听它，各处不另比一遍。
nonisolated struct StateChange: Equatable, Sendable {
    /// 从该先看的排起：几件一起变时先放前面的
    enum Kind: Int, Sendable { case asks, failed, done, replied, started, reopened }

    let work: UUID
    let kind: Kind
    let at: Date
    /// 这个变化算哪台的（`SyncDriver.fromCatchUp`）；点完成在哪台都行，不算某一台的
    let host: String?

    static func between(_ old: SessionFeed.Page, _ new: SessionFeed.Page) -> [StateChange] {
        let before = old.board, after = new.board
        let handed = CueDuty.handed(from: old.cue, to: new.cue)
        let moved = after.moved(from: before), entered = after.entered(from: before)
        let held = Dictionary(after.held.map { ($0.id, $0) }) { first, _ in first }
        let changes = Array(moved.keys) + entered.filter { after.column(of: $0) == .advancing || after.column(of: $0) == .waiting }
        return changes.compactMap { flight -> StateChange? in
            guard case .task(let work) = flight, let column = after.column(of: flight), let item = after.item(work) else { return nil }
            let session = held[flight]?.session ?? item.agent?.state, was = moved[flight]
            let given = session.map { session in handed.contains { $0.holds(for: session) } } ?? false
            let kind: Kind? = switch column {
            case .done: .done
            // 还是做完前的那一停，也不是 Cue 刚交来的：撤销、重开，不是又问了、又答了一次
            case .waiting where was == .done && session?.stateSince == before.item(work)?.agent?.state.stateSince && !given: .reopened
            case .waiting: session.map(Kind.init(stopOf:))
            case .advancing: .started
            case .todo: was == .done ? .reopened : nil
            }
            guard let kind else { return nil }
            // Cue 现在交来的可能是早就停下的一条：交过来就是刚才，算它那台的
            if given, column == .waiting { return StateChange(work: work, kind: kind, at: .now, host: new.cueRead.digest.hostID) }
            let at = kind == .done ? item.task.completedAt : kind == .reopened ? item.task.edited : session?.stateSince ?? item.task.startedAt
            return StateChange(work: work, kind: kind, at: at ?? .now, host: kind == .done || kind == .reopened ? nil : session?.hostID)
        }
        .sorted { ($0.kind.rawValue, $0.at) < ($1.kind.rawValue, $1.at) }
    }
}

/// 轻重：每种变化给多重的光、声、触感，全 App 只有这一张表。
/// 「等你」「有新回复」的声音不在这里放：到不到你、横幅带不带声由提示那条路定（`AlertCenter.reach`），哪一声是 `AlertKind.tone`。
nonisolated struct StateMark: Equatable, Sendable {
    struct Light: Equatable, Sendable {
        enum Tone: Sendable { case reply, asks, working }

        let tone: Tone
        var strength = 1.0
        /// 1 是走完全程退净；不到 1 的漫到那儿就退回左沿，留下平时那道光
        var reach = 1.0
    }

    enum Feel: Sendable { case press, land, soft, warning, error }

    var light: Light?
    var sound: Sound?
    var feel: Feel?
    /// 卡落定的那一下
    var landing: Landing?

    struct Landing: Equatable, Sendable {
        let sound: Sound
        let feel: Feel
    }
}

extension StateChange.Kind {
    /// 停下来的这一停是哪一种
    nonisolated init(stopOf session: SessionState) {
        self = switch session.state {
        case _ where session.stranded != nil: .failed
        case .known(.waitingForUser): .asks
        case .known(.error) where session.halt != nil: .asks
        case .known(.error), .known(.interrupted): .failed
        default: .replied
        }
    }

    nonisolated var mark: StateMark {
        switch self {
        case .asks: StateMark(light: .init(tone: .asks, reach: 0.62), feel: .warning)
        case .failed: StateMark(feel: .error)
        case .replied: StateMark(light: .init(tone: .reply, strength: 0.5), feel: .soft)
        case .done: StateMark(light: .init(tone: .reply, strength: 0.5), feel: .soft)
        case .started, .reopened: StateMark(light: .init(tone: .working, strength: 0.45))
        }
    }

    /// 你亲手按的那一下。
    nonisolated var pressed: StateMark {
        switch self {
        case .done: StateMark(light: .init(tone: .reply), sound: .check, feel: .press, landing: .init(sound: .drop, feel: .land))
        case .reopened: StateMark(light: mark.light, sound: .undo)
        case .asks, .failed, .replied, .started: mark
        }
    }
}
