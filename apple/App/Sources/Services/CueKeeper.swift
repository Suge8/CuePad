#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import CueText
import Foundation
import Observation
import os

@Observable
final class CueKeeper {
    nonisolated static let patrolsPerDay = 3

    struct Setup {
        var recorder: StateRecorder
        var launch: @Sendable (AgentKind) async throws -> CueLaunch?
        var runtimes: [AgentKind: any AgentRuntime]
        var helper: URL
        var library: URL
        var piAgentDirectory: URL
        var timing: CueTiming
        var fetchFile: FileFetching
        var finished: (CueRound) -> Void

        var directory: URL { library.appending(path: "Cue", directoryHint: .isDirectory) }
    }
    var store: CueStore { setup.recorder.store }
    var now: Date { store.timing.now() }

    nonisolated static let log = Logger(subsystem: AppIdentity.id, category: "cue")

    let setup: Setup
    private let inputs: AsyncStream<Input>
    let input: AsyncStream<Input>.Continuation
    var progress: Progress
    var marks: CueMarks { progress.marks ?? CueMarks(0) }
    var phase = Phase.starting(failures: 0)
    var brainSettings: BrainSettings?
    var shifts = 0
    @ObservationIgnored var detour: Detour?
    /// 这次停摆里告诉过你的那个错：同一次停摆里一轮轮重复（如额度）只说一次；一轮做成就清掉（`recovered`）
    var toldFailure: String?
    var setbacks: [Setback] = []
    var setback: Setback? { setbacks.min { ($0.retryAt ?? .distantFuture) < ($1.retryAt ?? .distantFuture) } }
    var stuck: Bool { setbacks.contains(where: \.stuck) }

    func firstError(_ wake: CueWake) -> Bool { !setbacks.contains { $0.wake == wake } }

    func edit(_ wake: CueWake, _ change: (inout Setback) -> Void) {
        setbacks = setbacks.map { held in
            var held = held
            if held.wake == wake { change(&held) }
            return held
        }
    }
    var timer: Task<Void, Never>?
    @ObservationIgnored var heardAt: SuspendingClock.Instant
    @ObservationIgnored var outage: Outage?

    enum Outage {
        case switched
        case down
    }
    @ObservationIgnored var retrying: String?
    @ObservationIgnored var trouble: CueHealth.Failure?
    @ObservationIgnored var failover: CueHealth.Failover?
    @ObservationIgnored var writtenHealth: CueHealth?
    /// 它读过没答上、要再交一次的。只在内存：重启从库里没答的认回来（`claimUnanswered`）
    @ObservationIgnored var owed: Set<UUID> = []
    @ObservationIgnored var claimed = false
    @ObservationIgnored var unfired: [CueFire] = []
    @ObservationIgnored var greeting: Date?
    @ObservationIgnored var fetchingFiles: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var unfetchable: Set<UUID> = []

    init(_ setup: Setup) {
        self.setup = setup
        heardAt = setup.timing.awake()
        (inputs, input) = AsyncStream.makeStream()
        do {
            progress = try JSONDecoder().decode(Progress.self, from: Data(contentsOf: setup.directory.appending(path: "keeper.json")))
        } catch CocoaError.fileReadNoSuchFile {
            progress = Progress()
        } catch {
            Self.log.error("Cue 的对账进度读不出，从头算起：\(error.localizedDescription, privacy: .public)")
            progress = Progress()
        }
    }

    struct Snapshot {
        enum State: Equatable {
            case starting, idle, turn, retiring, resting, stalled
            case restarting(at: Date)
        }

        var state: State
        var setbacks: [Setback]
        var turn: CueRound?
        var greeted: Bool
    }

    var snapshot: Snapshot {
        let state: Snapshot.State = switch phase {
        case .starting: .starting
        case .restarting(_, _, let at): .restarting(at: at)
        case .running(let shift) where shift.retiring: .retiring
        case .running(let shift) where shift.turn != nil: .turn
        case .running: stuck ? .stalled : setbacks.isEmpty ? .idle : .resting
        }
        return Snapshot(
            state: state, setbacks: setbacks, turn: turn?.round, greeted: progress.greeted != nil)
    }
    let speech = LiveDraftFeed()
    /// 通话里说的、回复要边写边念的那几句（`CueEnvelope.spokenNote`）。只在内存：通话断了就不用念了
    @ObservationIgnored var spoken: Set<UUID> = []

    /// 卡在哪：额度、登录，又没有别家可换。与别的会话断在同一处的，界面上并成一张卡（`CueStore.outages`）
    private var fault: Fault? {
        guard stuck, let trouble, let settings = brainSettings, let runtime = settings.runtime.known else { return nil }
        let model = settings.model.flatMap(runtime.modelKey).map { ModelOption(key: $0, name: "", thinkingLevels: []) }
        return ErrorSummary(trouble.text).fault(agent: runtime, model: model, at: trouble.at)
    }

    var work: (state: WorkState, detail: String?, step: CueActivity.Touch?, row: UUID?) {
        switch phase {
        case .restarting(let failures, let reason, _) where setup.timing.isDown(after: failures): return (.error, reason.text, nil, nil)
        case .starting, .restarting: return (.settled, nil, nil, nil)
        case .running(let shift):
            guard let turn = shift.turn else { return (.settled, nil, nil, nil) }
            guard let call = turn.round.running else { return (.thinking, nil, nil, turn.round.row) }
            return (.tool, call.detail, call.step, turn.round.row)
        }
    }

    func beginRound(_ wake: CueWake, sent: [String], at date: Date) -> CueRound {
        CueRound(wake: wake, startedAt: date, sent: sent)
    }

    func close(_ round: CueRound) {
        var round = round
        round.finishedAt = now
        round.context = shift?.context?.used
        setup.finished(round)
    }

    private func publish() async {
        do {
            let work = work
            try await setup.recorder.updateCue(work.state, detail: work.detail, fault: fault, step: work.step, round: work.row, context: shift?.context)
        } catch {
            Self.log.error("Cue 此刻的样子没能写进资料库：\(error.localizedDescription, privacy: .public)")
        }
        writeHealth()
    }

    func run() async {
        let (store, input) = (self.store, input)
        await withDiscardingTaskGroup { group in
            group.addTask {
                do {
                    for try await _ in store.observe({ store in
                        Signal(
                            toDeliver: try store.cueMessagesToDeliver().map(\.id), lastYou: try store.cueLastYou()?.said,
                            active: try store.cueBoardActive(), schedules: try store.cueScheduleLines().compactMap(\.remindAt), profile: try store.cueProfile(),
                            written: try store.lastWrite(), runtime: try store.runtimeDeadlines(), stalls: try store.cueStalls())
                    }) { input.yield(.kick) }
                } catch {
                    Self.log.error("Cue 订阅资料库失败：\(error.localizedDescription, privacy: .public)")
                }
            }
            await publish()
            if progress.marks == nil {
                do {
                    let now = self.now
                    progress.marks = try store.snapshot { try $0.cueChanges(after: CueMarks(0), at: now) }.value.told
                    save()
                } catch {
                    Self.log.error("Cue 读变化失败：\(error.localizedDescription, privacy: .public)")
                }
            }
            await startShift()
            await publish()
            loop: for await next in inputs {
                switch next {
                case .stop: break loop
                case .kick, .settle: break
                case .brain(let id, let event): if shift?.id == id { await handle(event) }
                }
                await reconcile()
                await publish()
                if case .settle(let done) = next { done.resume() }
            }
            group.cancelAll()
        }
        timer?.cancel()
        if let shift { await retire(shift) }
        clearHealth()
    }

    @discardableResult
    func stop() -> @Sendable () async -> Void {
        fetchingFiles.values.forEach { $0.cancel() }
        fetchingFiles = [:]
        input.yield(.stop)
        let wait = shift?.brain.stop()
        return { await wait?() }
    }
}
#endif
