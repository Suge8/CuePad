#if os(macOS)
import CueBridge
import CueStore
import CueTestSupport
import Darwin
import Foundation
import Synchronization
import Testing
@testable import CuePad

/// SplitMix64：同一个种子出同一串数。
nonisolated struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

extension CueHostTests {
    private enum Move: String {
        case say, kill, restart, rename, model, vanish, refuse, remind, retry, breathe
        static let deck: [Move] = [.say, .say, .say, .kill, .restart, .rename, .model, .vanish, .refuse, .remind, .retry, .breathe, .breathe]
    }

    static let chaosSeeds: UInt64 = 200
    /// 这批种子分几段、一段一条用例，各在自己的时限与库的释放检查之内：整批放一条，CI 那台三核的机器上要 80–130 秒，压着时限。
    /// 各段依次跑（`.serialized`）：一段自己就并排着 `chaosLanes` 个值班，几段再同时跑，那台机器上一段要三百多秒。
    nonisolated static let chaosParts: UInt64 = 3
    /// 一段里并排几个值班（各自一个库、一个 Pi）：一个种子多半要重起 Pi，一个值班挨个跑约半秒一个，二百个要一分半。
    static let chaosLanes: UInt64 = 8

    /// 一个种子一段：按种子排几步（你说话、杀掉大脑、重启值班、改名换大脑、就地换模型、定时到点、跳到重试时刻、停一下），
    /// 换到提供方没有的模型（回合里才被拒）或 Pi 不认的提供方（起大脑时就被拒），同时模型按同一个种子在任一次请求上出错（含额度用完：换到起不来的另一家再轮回来），一直到值班头一回停下；再停止出错推到底，断言回到空闲、
    /// 你的每句话都交出、答上且有回应、只答一次（交给大脑的话任何时候都在某一格里：在答、待重试或退回），到点的定时都做完，
    /// 你选的能用的模型没被改回过（含改回默认），选了用不了的就改回能用的、说了没换成它，只剩一个大脑进程。每个值班挨个跑分到的种子，
    /// 第一个不对的种子停下并写进失败信息。单跑一个（每个值班各跑一遍，时序各不相同）：TEST_RUNNER_CUEPAD_CUE_SEED=<种子>。
    @Test(.serialized, arguments: 0..<chaosParts)
    func 任一轮按种子出错_与重启换大脑自醒重试新消息交错_每次回到空闲每句话都有着落(part: UInt64) async throws {
        let single = ProcessInfo.processInfo.environment["CUEPAD_CUE_SEED"].flatMap(UInt64.init)
        let seeds = single.map { $0 % Self.chaosParts == part ? [$0] : [] } ?? Array(stride(from: part, to: Self.chaosSeeds, by: Int(Self.chaosParts)))
        guard !seeds.isEmpty else { return }
        let lanes: [[UInt64]] = single.map { seed in Array(repeating: [seed], count: Int(Self.chaosLanes)) }
            ?? (0..<Int(Self.chaosLanes)).map { lane in stride(from: lane, to: seeds.count, by: Int(Self.chaosLanes)).map { seeds[$0] } }
        let drawn = try await withThrowingTaskGroup(of: [CueModel.Draw: Int].self) { group in
            for seeds in lanes { group.addTask { try await Self.chaos(seeds) } }
            var total: [CueModel.Draw: Int] = [:]
            for try await lane in group { total.merge(lane, uniquingKeysWith: +) }
            return total
        }
        // 每种回法都真碰到过：出错窗口或抽签一变窄，这里先红，免得整个用例悄悄什么都没测。
        // 一段的种子少，单看一段会偶发不够：各段加起来，最后跑完的那段查整批
        guard single == nil, let total = Self.chaosDrawn.withLock({ state -> [CueModel.Draw: Int]? in
            state.parts.insert(part)
            state.drawn.merge(drawn, uniquingKeysWith: +)
            guard state.parts.count == Int(Self.chaosParts) else { return nil }
            defer { state = ([], [:]) }
            return state.drawn
        }) else { return }
        for draw in CueModel.Draw.allCases {
            #expect(total[draw, default: 0] >= Self.chaosLeast, "\(draw) 只出现 \(total[draw, default: 0]) 次：\(total)")
        }
    }

    /// 每种回法在默认这批种子里至少出现的次数
    static let chaosLeast = 8
    /// 跑完的各段与它们碰到的回法；凑齐一批就交出并清空（同一个进程里再跑一遍从头算）
    private static let chaosDrawn = Mutex<(parts: Set<UInt64>, drawn: [CueModel.Draw: Int])>(([], [:]))

    private static func chaos(_ seeds: [UInt64]) async throws -> [CueModel.Draw: Int] {
        let rig = try await Rig(timing: { $0.slowRestarts = [.seconds(60)] })
        try await rig.store.recordMacAgents(
            host: TestApp.hostID, name: "测试 Mac", [MacAgent(kind: .pi, model: nil, models: []), MacAgent(kind: .claudeCode, model: nil, models: [])])
        for seed in seeds {
            let broken: String?
            do { broken = try await chaos(rig, seed: seed) } catch { broken = "\(error)" }
            if let broken {
                Issue.record("种子 \(seed)（单跑：TEST_RUNNER_CUEPAD_CUE_SEED=\(seed)）：\(broken)")
                break
            }
        }
        await rig.stop()
        return rig.model.drawn
    }

    private static func chaos(_ rig: Rig, seed: UInt64) async throws -> String? {
        var random = SeededRandom(seed: seed)
        // 按写入先后圈出这个种子的话，不按时间：值班按跳过的钟记时间，工具服务（tell）按真钟，跳过退避后两边对不上
        let since = try await rig.store.lastWrite()
        rig.model.failing(seed: seed)
        var said: [(id: UUID, text: String)] = [], moves: [Move] = [], model: String?, unusable: Set<String> = []
        for step in 0..<Int.random(in: 3...6, using: &random) {
            let move = Move.deck.randomElement(using: &random)!
            moves.append(move)
            switch move {
            case .say:
                let text = "种子 \(seed) 第 \(step) 句 \(UUID().uuidString.prefix(4))"
                said.append((try await rig.store.addCueMessage(.you, text: text).id, text))
            case .kill:
                if let brain = rig.brainPIDs.first { kill(brain, SIGKILL) }
            case .restart:
                // 新值班起来会认领交了没答的话重交：丢了的话要在重启前查，不然被认领盖住
                if let lost = try await dropped(rig) { return "步子 \(moves.map(\.rawValue))，重启值班前交给大脑的话没答、也不在任何一轮里、没排重试：\(lost)" }
                try await rig.services.updateCue { $0.hostID = "mac-b" }
                try await eventually("这台的值班停下") { rig.services.cue.keeper == nil }
                let here = TestApp.hostID
                try await rig.services.updateCue { $0.hostID = here }
                try await eventually("这台的值班重新起来") { rig.services.cue.keeper != nil }
            case .rename:
                try await rig.services.updateCue { $0.name = "Cue \(seed)-\(step)" }
            case .model:
                let chosen = try await rig.store.cueProfile()?.model == "fake/fake-model-2" ? "fake/fake-model" : "fake/fake-model-2"
                try await rig.services.updateCue { $0.model = chosen }
                model = chosen
            case .vanish, .refuse:
                let chosen = move == .vanish ? "fake/no-such-model-\(seed)-\(step)" : "nosuchprovider-\(seed)/x\(step)"
                try await rig.services.updateCue { $0.model = chosen }
                model = chosen
                unusable.insert(chosen)
            case .remind:
                _ = try await rig.store.noteCueLine("种子 \(seed) 第 \(step) 个定时", source: .you, remindAt: rig.clock.now)
            case .retry:
                rig.skipBackoff()
            case .breathe:
                try await Task.sleep(for: .milliseconds(Int.random(in: 0...50, using: &random)))
            }
        }

        /// 推到值班停下。`holding`：还在出错，到 15 秒没停下就不等了，交给停止出错后的那一遍
        func settle(holding: Bool = false) async throws -> String? {
            let deadline = ContinuousClock.now + .seconds(holding ? 15 : 20)
            while true {
                guard let left = try await unsettled(rig) else {
                    // 看着停下了：先让值班把手上的过完再看一遍，它此刻的样子可能还没跟上刚到的事
                    try await rig.reconciled()
                    if try await unsettled(rig) == nil { return nil }
                    continue
                }
                if let lost = try await dropped(rig) { return "步子 \(moves.map(\.rawValue))，交给大脑的话没答、也不在任何一轮里、没排重试：\(lost)" }
                guard ContinuousClock.now < deadline else { return holding ? nil : "步子 \(moves.map(\.rawValue))，20 秒内没停下：\(left)" }
                rig.skipBackoff()
                // 等它变一下再看，不空转：八个值班共用主线程，空转逼着它们一遍遍对账，把真在干活的 Pi 与值班挤慢
                await rig.changed()
            }
        }
        // 出错一直持续到值班头一回停下：步子之后那几轮（重试、换大脑后重放、新消息）都可能出错，不只步子发出后的几毫秒
        if let broken = try await settle(holding: true) { return broken }
        rig.model.failing(seed: nil)
        if let broken = try await settle() { return broken }
        // 没有一次请求用上那个模型就没有提供方的明确信号，设置照旧；他再说一句，那一轮提供方说不存在，才改回
        if let model, unusable.contains(model), try await rig.store.cueProfile()?.model == model {
            let text = "种子 \(seed) 换完模型再说一句"
            said.append((try await rig.store.addCueMessage(.you, text: text).id, text))
            if let broken = try await settle() { return broken }
        }
        var talk: [CueMessage] = [], cursor = since
        while case let page = try await rig.store.cueMessagePage(after: cursor), !page.entries.isEmpty {
            talk += page.entries.map(\.message)
            cursor = page.through
        }
        func shown() -> String { "\(talk.map { "\($0.author.rawValue)：\($0.text.suffix(40))" })" }
        let kept = try await rig.store.cueProfile()?.model
        if let model, !unusable.contains(model), kept != model {
            return "步子 \(moves.map(\.rawValue))，选的 \(model) 被改回 \(kept ?? "默认")：\(shown())"
        }
        if let kept, !(kept.hasPrefix("fake/") && CueModel.served.contains(String(kept.dropFirst("fake/".count)))) {
            return "步子 \(moves.map(\.rawValue))，停下时的模型 \(kept) 用不了：\(shown())"
        }
        if let model, unusable.contains(model), !talk.contains(where: { $0.author == .known(.cue) && $0.text.contains("更换 \(model) 失败") }) {
            return "步子 \(moves.map(\.rawValue))，选的 \(model) 用不了被改回却没说：\(shown())"
        }
        // 提供方有的模型：说过" 失败："它就是中途改回过（之后又被下一次换模型盖住，最后的设置看不出来）
        if let wrong = talk.first(where: { line in
            line.author == .known(.cue) && (line.text.contains("Couldn’t switch") || line.text.contains(" 失败：") && !unusable.contains { line.text.contains("更换 \($0) 失败") })
        }) {
            return "步子 \(moves.map(\.rawValue))，能用的模型中途被改回过（\(wrong.text)）：\(shown())"
        }
        // 重启值班、杀掉重起、换大脑之后，旧的大脑都该停掉
        let brainsGone = ContinuousClock.now + .seconds(3)
        while rig.brainPIDs.count > 1 {
            guard ContinuousClock.now < brainsGone else { return "步子 \(moves.map(\.rawValue))，停下 3 秒后还有 \(rig.brainPIDs.count) 个大脑进程 \(rig.brainPIDs)" }
            try await Task.sleep(for: .milliseconds(100))
        }
        for (id, text) in said {
            if talk.count(where: { $0.author == .known(.cue) && $0.text.contains("收到：\(text)") }) > 1 { return "步子 \(moves.map(\.rawValue))，「\(text)」答了不止一次：\(shown())" }
            // 假模型不说话时只读文件（他看不到）或 tell（有字），所以他看得到的回应都有字
            if !talk.contains(where: { $0.answeredRequests?.contains(id) == true && !$0.text.isEmpty }) {
                return "步子 \(moves.map(\.rawValue))，「\(text)」算答上了却没有回应：\(shown())"
            }
        }
        return nil
    }

    /// 交给了大脑、没答上，却哪一格都不在的话：不在这一轮、不在等大脑收下（`Shift.unanswered`）、没排重试、没在退回（`owed`），之后也没有谁再碰它。
    /// 先读值班再读资料库，期间刚交出去的话会被误认，所以隔一次对账再看一遍，两遍都在才算。
    private static func dropped(_ rig: Rig) async throws -> [UUID]? {
        func lost() async throws -> Set<UUID> {
            guard let keeper = rig.services.cue.keeper else { return [] }
            let held = Set(keeper.shift?.unanswered ?? []).union(keeper.setbacks.flatMap(\.held)).union(keeper.owed)
            return Set(try await rig.store.cueMessagesUnanswered()).subtracting(held)
        }
        let first = try await lost()
        guard !first.isEmpty else { return nil }
        try await rig.reconciled()
        let still = first.intersection(try await lost())
        return still.isEmpty ? nil : Array(still)
    }

    private static func unsettled(_ rig: Rig) async throws -> String? {
        guard let keeper = rig.services.cue.keeper else { return "没在值班" }
        let snapshot = keeper.snapshot
        let store = rig.store, now = rig.clock.now
        let (waiting, unanswered, due) = try store.snapshot {
            (try $0.cueMessagesToDeliver().map(\.text), try $0.cueMessagesUnanswered(), try $0.dueCueSchedules(at: now).map(\.text))
        }.value
        guard snapshot.state != .idle || !waiting.isEmpty || !unanswered.isEmpty || !due.isEmpty else { return nil }
        return "此刻 \(snapshot.state)、等着重来 \(snapshot.setbacks.map(\.wake))、没交出 \(waiting)、交了没答 \(unanswered.count) 句、到点没做 \(due)"
    }
}
#endif
