#if os(macOS)
import AppKit
import CueBridge
import CueStore
import CueSync
import Foundation

/// 断在源头的会话（`SessionState.halt`）由它们的 Mac 从这里接回来。按源头，不按会话：起一个不留记录的小会话，用停在这里的那个模型问一句，
/// 通了，停着的几条错开接着做；不通，隔得更久再问。不拿停着的会话试：没通的每一次都会在那条对话里多一句「继续」。
/// 几时问：没网的等网络回来，额度的等到点，别的隔一阵；登录好了、网络回来、Mac 醒来、他回到 CuePad 时当场问（`hurry`）。
/// 停着的几条与几时起停的都在库里，这里只记问过几回：CuePad 重开就从头数，多问一两次。
@MainActor
final class Recovery {
    /// 一处源头断了多久、问过几回。接上了又断的接着数，不然刚通就又堵的那种会一直很快地来回试
    private struct Tries {
        var since: Date
        var count = 0
        /// 问得通、让停着的接着做了几回
        var resumed = 0
        var last: Date
    }

    private enum Answer {
        case through
        case stillOut(Fault?, detail: String)
    }

    private let setup: CueKeeper.Setup
    private let ask: (CueBrainConfig, String) async throws -> String
    private let cue: () -> CueKeeper?
    private var outages: [Outage.ID: Outage] = [:]
    private var watches: [Outage.ID: Task<Void, Never>] = [:]
    /// 正在等的那一段，取消就是不等了、当场问
    private var pauses: [Outage.ID: Task<Void, Never>] = [:]
    private var tries: [Outage.ID: Tries] = [:]
    private var expecting: Task<Void, Never>?
    private var store: CueStore { setup.recorder.store }
    private var timing: Timing { store.timing }

    init(setup: CueKeeper.Setup, ask: @escaping (CueBrainConfig, String) async throws -> String, cue: @escaping () -> CueKeeper?) {
        self.setup = setup
        self.ask = ask
        self.cue = cue
    }

    func follow(wakes center: NotificationCenter) async throws {
        let host = setup.recorder.hostID
        let returns = NetworkReturns.stream(), wakes = center.notifications(named: NSWorkspace.didWakeNotification)
        let visits = NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification)
        let nudges = [
            Task { for await _ in returns { hurry { $0 != .quota } } },
            Task { for await _ in wakes { hurry { $0 != .quota } } },
            Task { for await _ in visits { hurry(quietFor: Self.lull) { $0 == .login } } },
        ]
        defer {
            nudges.forEach { $0.cancel() }
            expecting?.cancel()
            watches.values.forEach { $0.cancel() }
            (watches, outages) = ([:], [:])
        }
        for try await all in store.observe({ try $0.outages() }) {
            outages = Dictionary(uniqueKeysWithValues: all.filter { $0.id.host == host }.map { ($0.id, $0) })
            // 只断了 Cue 的由它自己接（`CueKeeper`）
            let halting = outages.filter { !$0.value.sessions.isEmpty }.keys
            for id in watches.keys where !halting.contains(id) { watches.removeValue(forKey: id)?.cancel() }
            for id in halting where watches[id] == nil { watches[id] = Task { await tend(id) } }
        }
    }

    /// 这几类多半好了：不等到点，当场问。Cue 自己断着的也一样。
    func hurry(quietFor lull: TimeInterval = 0, _ kinds: (Fault.Kind) -> Bool) {
        let now = timing.now()
        for (id, pause) in pauses where kinds(id.kind) && tries[id].map({ $0.count == 0 || now.timeIntervalSince($0.last) >= lull }) != false { pause.cancel() }
        cue()?.hurry(kinds)
    }

    /// 他去了一处我们看不见登没登完的地方（中转、终端）：这几分钟里勤问
    func expect(_ kind: Fault.Kind) {
        expecting?.cancel()
        expecting = Task { [timing] in
            for _ in 0..<Self.looks {
                guard (try? await timing.sleep(Self.look)) != nil, outages.keys.contains(where: { $0.kind == kind }) else { return }
                hurry { $0 == kind }
            }
        }
    }

    private func tend(_ id: Outage.ID) async {
        let now = timing.now()
        if tries[id].map({ now.timeIntervalSince($0.last) > Self.forgets }) ?? true { tries[id] = Tries(since: now, last: now) }
        while let outage = outages[id] {
            await pause(outage)
            guard !Task.isCancelled, let outage = outages[id], let session = outage.sessions.last else { return }
            let answer = await probe(session)
            guard !Task.isCancelled else { return }
            tries[id]?.count += 1
            tries[id]?.last = timing.now()
            do {
                switch answer {
                case .through where tries[id]!.resumed == Self.relapses:
                    AppServices.log.notice("源头问得通、接着做却又断（\(id.kind.rawValue, privacy: .public)），不再接，等他看")
                    return try await store.strand(outage)
                case .through:
                    tries[id]!.resumed += 1
                    AppServices.log.notice("源头通了（\(id.kind.rawValue, privacy: .public)），接着做 \(outage.sessions.count) 条")
                    for session in outage.sessions {
                        try await store.resume(session)
                        try await timing.sleep(Self.apart)
                    }
                case .stillOut(let fault?, let detail) where fault.kind.isShared && (fault.kind != id.kind || id.kind == .quota):
                    try await store.refault(outage, to: fault, saying: detail)
                case .stillOut:
                    if [.busy, .offline].contains(id.kind), NetworkReturns.isOnline, let since = tries[id]?.since, timing.now().timeIntervalSince(since) > Self.patience {
                        try await store.strand(outage)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                AppServices.log.error("停着的会话没能接着做，过一阵再试：\(String(describing: error), privacy: .public)")
            }
        }
    }

    /// 等到该问的时候，或有人催。没网时只等网络回来。
    private func pause(_ outage: Outage) async {
        let delays = Self.delays[outage.id.kind]!, wait = delays[min(tries[outage.id]?.count ?? 0, delays.count - 1)]
        let reset = outage.sessions.compactMap(\.fault?.until).min().map { $0.addingTimeInterval(Self.margin) }.flatMap { $0 > timing.now() ? $0 : nil }
        let pause = Task { [timing] in
            do { if let reset { try await timing.sleepUntil(reset) } else { try await timing.sleep(wait) } } catch { return }
            if !NetworkReturns.isOnline { for await online in NetworkReturns.online() where online { break } }
        }
        pauses[outage.id] = pause
        await withTaskCancellationHandler { await pause.value } onCancel: { pause.cancel() }
        pauses[outage.id] = nil
    }

    private func probe(_ session: SessionState) async -> Answer {
        guard let agent = session.agent.known else { return .stillOut(nil, detail: "") }
        do {
            guard let launch = try await setup.launch(agent) else { throw AgentRuntimeError.notInstalled(agent) }
            let config = try await setup.brain(
                agent, launch, model: session.model.map { agent.modelRef($0.key) }, effort: session.model?.thinkingLevels.first, systemPrompt: "Reply with OK and nothing else.", tools: nil)
            _ = try await ask(config, "OK?")
            return .through
        } catch {
            let raw = if case HostedSessionError.rejected(let said) = error { said } else { error.localizedDescription }
            AppServices.log.notice("源头还没通：\(raw, privacy: .public)")
            let summary = ErrorSummary(raw)
            return .stillOut(summary.fault(agent: agent, model: session.model, at: timing.now()), detail: summary.message ?? raw)
        }
    }

    private static let delays: [Fault.Kind: [Duration]] = [
        .offline: [2, 5, 15, 30, 60, 120].map(Duration.seconds), .busy: [15, 30, 60, 120, 300].map(Duration.seconds),
        .quota: [15, 30, 60].map { .seconds($0 * 60) }, .login: [5, 10, 30].map { .seconds($0 * 60) },
    ]
    /// 说好的恢复时刻之后多等一会儿：两边的钟差着一点
    private static let margin: TimeInterval = 20
    private static let look = Duration.seconds(15), looks = 20
    private static let apart = Duration.seconds(2)
    /// 问得通、接着做却马上又断，接这么多回就不再接：每一回都在对话里多一句、多花一次
    private static let relapses = 3
    /// 他来回切到 CuePad 时，刚问过的不再问
    private static let lull: TimeInterval = 60
    /// 有网、接了这么久也没接上，就要他看一眼
    private static let patience: TimeInterval = 30 * 60
    /// 接上之后这么久没再断，再断就是另一回
    private static let forgets: TimeInterval = 10 * 60
}
#endif
