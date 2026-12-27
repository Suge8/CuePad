#if os(macOS)
import CueAgent
import CueBridge
import CueStore
import CueTestSupport
import CueText
import Darwin
import Foundation
import Synchronization
import Testing
@testable import CuePad

extension CueHostTests {
    nonisolated final class LaunchGate: Sendable {
        private let state = Mutex((open: true, attempts: 0, elsewhere: (@Sendable () -> Void)?.none))
        var attempts: Int { state.withLock { $0.attempts } }
        func set(open: Bool) { state.withLock { $0.open = open } }

        func pass(_ launch: CuePad.CueLaunch) -> CuePad.CueLaunch? {
            state.withLock { state in
                state.attempts += 1
                return state.open ? launch : nil
            }
        }

        func whenTryingElsewhere(_ action: @escaping @Sendable () -> Void) { state.withLock { $0.elsewhere = action } }

        func passElsewhere() -> CuePad.CueLaunch? {
            state.withLock { state in
                defer { state.elsewhere = nil }
                return state.elsewhere
            }?()
            return nil
        }
    }

    nonisolated final class Clocks: Sendable {
        let app = JumpTiming()
        private let awakeSkipped = Mutex(Duration.zero)

        func awake() -> SuspendingClock.Instant { SuspendingClock.now.advanced(by: awakeSkipped.withLock { $0 }) }

        func jump(by duration: Duration, asleep: Bool = false) {
            if !asleep { awakeSkipped.withLock { $0 += duration } }
            app.jump(by: duration)
        }

        func jump(to date: Date) {
            let ahead = date.timeIntervalSince(app.now)
            if ahead > 0 { jump(by: .seconds(ahead)) }
        }
    }

    /// 大脑做完的每一轮（`CueDependencies.finished` 交来的）
    final class FinishedRounds {
        var rounds: [CueRound] = []
    }

    final class Rig {
        let model: CueModel
        let notifier = RecordingCueNotifier()
        let launches = LaunchGate()
        let finished = FinishedRounds()
        let app: TestApp
        let clocks = Clocks()
        var clock: JumpTiming { clocks.app }
        let folder: URL
        let brainDirectory: URL?
        var services: AppServices { app.services }
        var store: CueStore { services.store }

        init(
            usage: Int = 100, failingOnce: [String] = [], seesImages: Bool = true, asksOnEnable: Bool = false, brain: EvalBrain? = nil, standby: EvalBrain? = nil,
            crew: [MacAgent] = [],
            settleGate: Bool = false,
            patrolAfter: Duration = .seconds(3600), cacheLifetime: Duration = .seconds(3600),
            renewAt: Int = CueContext.renewAt, clock: @escaping @Sendable () -> Date = { .now }, timing tune: (inout CueTiming) -> Void = { _ in },
            prepare: ((Rig) async throws -> Void)? = nil
        ) async throws {
            model = try await CueModel(usage: usage, failingOnce: failingOnce, asksOnEnable: asksOnEnable)
            let port = model.port
            var timing = CueTiming(
                patrolAfter: patrolAfter, cacheLifetime: cacheLifetime, renewAt: renewAt,
                restarts: [.milliseconds(200), .milliseconds(200), .milliseconds(200)], retryWake: .seconds(1), sayWait: 5, quietHours: [], clock: clock)
            let clocks = clocks
            timing.awake = { clocks.awake() }
            tune(&timing)
            let launch = CuePad.CueLaunch(
                executable: settleGate ? try Self.gatedPi() : realPi, path: realPi.deletingLastPathComponent().path + ":/usr/bin:/bin", agents: [])
            let real = brain ?? standby
            let directory = real.map { _ in TestLibraries.makeDirectory() }
            brainDirectory = directory
            let brainLaunch: CuePad.CueLaunch? = if let real { try await real.launch(in: directory!, agents: crew) } else { nil }, runtime = real?.runtime, gate = launches
            let finished = finished
            app = TestApp(cue: CueDependencies(
                launch: { agent, _ in agent == runtime ? brainLaunch : agent == .pi ? gate.pass(launch) : gate.passElsewhere() },
                helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/cuepad"), notifier: notifier, timing: timing,
                finished: { finished.rounds.append($0) }),
                timing: clocks.app.timing, piForAll: !crew.isEmpty)
            let agent = app.piPaths.agentDirectory
            try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
            try Data(#"{"providers":{"fake":{"baseUrl":"http://127.0.0.1:\#(port)/v1","api":"openai-completions","apiKey":"fake","models":[{"id":"fake-model","contextWindow":200000,"input":\#(seesImages ? #"["text","image"]"# : #"["text"]"#)},{"id":"fake-model-2","contextWindow":200000,"reasoning":true,"input":["text"]}]}}}"#.utf8)
                .write(to: agent.appending(path: "models.json"))
            try Data(#"{"defaultProvider":"fake","defaultModel":"fake-model"}"#.utf8).write(to: agent.appending(path: "settings.json"))
            folder = app.directory.appending(path: "demo", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let project = try await app.services.store.createProject(name: "演示", color: "blue")
            try await app.services.store.setDirectory(folder.path, for: project.id)
            try await app.connect(.pi)
            app.services.start()
            try await app.syncs()
            try await prepare?(self)
            if let brain {
                try await brain.enable(self)
                if !crew.isEmpty { try await app.services.store.recordMacAgents(host: TestApp.hostID, name: "测试 Mac", crew) }
            } else {
                try await app.services.enableCue(on: TestApp.hostID, moving: false)
            }
            try await eventually("刚启用对过账") { self.services.cue.keeper?.snapshot.greeted == true }
        }

        static func handOverWork(_ rig: Rig) async throws {
            let project = try #require(try await rig.store.projects().first { $0.name == "演示" })
            _ = try await rig.store.createTask("整理周报", in: project.id)
        }

        func stop() async {
            await services.cue.stop()()
            services.cancelBackgroundWork()
            model.stop()
        }

        func say(_ text: String) async throws { try await store.addCueMessage(.you, text: text) }

        func jump(by duration: Duration, asleep: Bool = false) { clocks.jump(by: duration, asleep: asleep) }
        func jump(to date: Date) { clocks.jump(to: date) }

        func skipBackoff() {
            guard let keeper = services.cue.keeper else { return }
            let snapshot = keeper.snapshot
            let due: Date? = if case .restarting(let at) = snapshot.state { at } else { snapshot.setbacks.compactMap(\.retryAt).min() }
            if let due { jump(to: due) }
        }

        func reconciled() async throws {
            let keeper = try #require(services.cue.keeper)
            for _ in 0..<2 { await withCheckedContinuation { keeper.input.yield(.settle($0)) } }
        }

        /// 等已经开工的那一轮做完：先见到这一轮的动静（它 `tell` 的话、它调的工具有了结果）再调。
        /// 库里的「歇着」不能当做完：开工后才写进库，机器忙时动静先到，读到的还是开工前那次歇着。
        /// 动静到了，话就已经交给大脑，值班把手上这一步走完（`reconciled`）便记下了这一轮，记着的轮收尾时才清掉。
        func roundDone() async throws {
            try await reconciled()
            try await eventually("这一轮做完") { self.services.cue.keeper?.snapshot.turn == nil }
        }

        /// 等值班此刻的样子变一下（开工、一轮做完、排上或清掉重试、重起），最多等 `limit`：话答上、交出这类只在库里的变化不一定改它的样子。
        func changed(within limit: Duration = .milliseconds(100)) async {
            guard let keeper = services.cue.keeper else { return }
            func seen() -> (CueKeeper.Snapshot.State, [CueKeeper.Setback], UUID?) {
                let snapshot = keeper.snapshot
                return (snapshot.state, snapshot.setbacks, snapshot.turn?.id)
            }
            let before = seen(), deadline = ContinuousClock.now + limit
            while services.cue.keeper === keeper, seen() == before, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        func chose(model: String, effort: ThinkingLevel) async throws {
            try await services.updateCue {
                $0.model = model
                $0.effort = .known(effort)
            }
            try await eventually("大脑用上了选的模型") { self.health?.model == model }
        }

        private static func gatedPi() throws -> URL {
            let gate = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "CuePadKit/Tests/CueBridgeTests/Fixtures/settle-gate.ts")
            let script = TestLibraries.makeDirectory().appending(path: "pi")
            try """
                #!/bin/sh
                mkdir -p "$PI_CODING_AGENT_DIR/settle-gate"
                tee -a "$PI_CODING_AGENT_DIR/settle-gate/stdin.log" | '\(realPi.path)' "$@" -e '\(gate.path)'

                """.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return script
        }

        private var settleGate: URL { app.piPaths.agentDirectory.appending(path: "settle-gate", directoryHint: .isDirectory) }

        func armSettle() throws -> () async throws -> Void {
            try FileManager.default.createDirectory(at: settleGate, withIntermediateDirectories: true)
            try Data().write(to: settleGate.appending(path: "arm"))
            return { [settleGate] in
                try await eventually("Pi 收尾停住") { FileManager.default.fileExists(atPath: settleGate.appending(path: "held").path) }
            }
        }

        func releaseSettle() async throws {
            let gate = settleGate
            try Data().write(to: gate.appending(path: "release"))
            func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: gate.appending(path: name).path) }
            try await eventually("收尾闸放行") { exists("released") || exists("ceiling") }
            #expect(!exists("ceiling"), "收尾闸到了上限才放行：没看到 release")
        }

        func handed(_ text: String) async throws {
            try await eventually("「\(text)」交到 Pi") { self.handings(of: text) > 0 }
        }

        func handings(of text: String) -> Int {
            let log = settleGate.appending(path: "stdin.log")
            return ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").count { $0.contains(text) }
        }

        func remoteMac() async throws -> StateRecorder { try await app.runtimeRecorder(on: "mac-b") }

        var health: CueHealth? { CueHealth.read(library: app.directory.appending(path: "Library")) }

        func count(_ text: String) async throws -> Int {
            try await store.cueMessages().count { $0.author == .known(.cue) && $0.text.contains(text) }
        }

        func image() throws -> String { CueFormat.imageMarkup(key: try store.files.store(pngData(shade: 0.5))) }

        @discardableResult
        func message(_ author: CueAuthor, containing text: String, skippingBackoff: Bool = false) async throws -> CueMessage {
            var found: CueMessage?
            try await eventually("\(author) 说「\(text)」") {
                if skippingBackoff { self.skipBackoff() }
                found = try await self.store.cueMessages().last { $0.author == .known(author) && $0.text.contains(text) }
                return found != nil
            }
            return found!
        }

        /// 这个 Rig 的 Cue 的大脑：工作目录是这个库的 Cue 工作目录的进程（别的测试也在起 Pi）里，父进程不在其中的那个。
        /// 在全部进程里找：CuePad 起的进程经中转挂到 launchd 下（`ChildProcess`），不是测试进程的子进程。同在这个目录、不是大脑的不算：
        /// 中转的外层 shell（测试进程的子进程，起一个大脑时活十几毫秒）；大脑起的工具服务（`cuepad`），大脑退出那一刻它的父进程一时换成 launchd；
        /// 列出之后、查完之前已经退出的。不然扫到一半碰上就多算（起不来的模型让大脑一起就退，换几次模型就容易碰上）。
        var brainPIDs: [pid_t] {
            let inWork = workPIDs, relay = getpid()
            return inWork.filter { pid in
                guard let executable = Self.executable(of: pid), executable != Self.toolServer else { return false }
                let parent = Self.parent(of: pid)
                return parent != 0 && parent != relay && !inWork.contains(parent)
            }
        }

        var toolServerPIDs: [pid_t] {
            let brains = brainPIDs
            return workPIDs.filter { brains.contains(Self.parent(of: $0)) && Self.executable(of: $0) == Self.toolServer }
        }

        private static let toolServer = "cuepad"

        private static func executable(of pid: pid_t) -> String? {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            return URL(filePath: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).lastPathComponent
        }

        private static func parent(of pid: pid_t) -> pid_t {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return 0 }
            return pid_t(info.pbi_ppid)
        }

        private var workPIDs: [pid_t] {
            let work = app.directory.appending(path: "Library/Cue/work").resolvingSymlinksInPath().path
            var pids = [pid_t](repeating: 0, count: 8192)
            let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
            return pids.prefix(max(0, count)).filter { pid in
                guard pid > 0 else { return false }
                var info = proc_vnodepathinfo()
                guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return false }
                let cwd = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return URL(filePath: cwd).resolvingSymlinksInPath().path == work
            }
        }
    }
}
#endif
