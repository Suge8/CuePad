#if os(macOS)
import CueStore
import Foundation
import os

/// 托管会话是 CuePad 起的、一个会话一个进程的几家（Claude Code、Codex、Grok、dsh）的进程只在这里登记与收尾，各家只给出这个会话的
/// `SessionLink`（怎么停下这一轮）与进程（怎么请它退出，`ChildProcess.stop()`）：
/// - 起进程（开、接着）：先拿 `admission()`，进程一起来（握手之前）就 `admit`，失败时只收自己起的那个。
///   `stop()`（App 退出、接入断开）之后到下一次 `start()` 之前拿不到、登记不上：起到一半的收掉，不留没人收的进程。
/// - 请它退出（结束、闲置到点、让出，都经各家的 `SessionLink.end` 到 `retire`）：这一刻就下桥，之后的话经 `AgentRuntime.resume` 接着它；
///   随后先停下在跑的这一轮（`SessionLink.abort`：Agent 自己把被中断的这一轮写进会话记录；Claude Code 2.1.318、dsh 0.2.1 只关输入时不写），
///   至多等 `AgentTimeouts.stop`，再关输入、宽限后 SIGTERM、再宽限后 SIGKILL。下桥后它的 `SessionLink` 照常能停下这一轮，发布到桥上的都落空。
/// - 接着同一会话（`resume`）：同一会话同时只有一次恢复（`Resumptions`）；先等这个会话的旧进程收完再起新的，
///   同一会话同一时刻只有一个进程写会话文件。在收的不重催，没在收的（输出断了、进程还在）照 `ChildProcess.stop()` 收。
///   有上限：停这一轮的时限加两段宽限。
@MainActor
final class HostedProcesses {
    private static let log = Logger(subsystem: AppIdentity.id, category: "hosted")

    private struct Entry {
        let process: ChildProcess
        var sessionID: String?
        var leaving: Task<Void, Never>?
    }

    struct Admission {
        fileprivate let era: Int
    }

    private let bridge: Bridge
    private let timing: Timing
    private let resumptions = Resumptions()
    private var entries: [pid_t: Entry] = [:]
    private var era: Int? = 0
    private var eras = 0

    init(bridge: Bridge, timing: Timing) {
        self.bridge = bridge
        self.timing = timing
    }

    func start() {
        if era == nil { era = eras }
    }

    func admission() throws -> Admission {
        guard let era else { throw CancellationError() }
        return Admission(era: era)
    }

    func admit(_ process: ChildProcess, for sessionID: String?, _ admission: Admission) async throws {
        guard era == admission.era else {
            await process.stop()
            throw CancellationError()
        }
        entries[process.pid] = Entry(process: process, sessionID: sessionID)
        Task { [weak self] in
            _ = await process.waitForExit()
            if self?.entries[process.pid]?.process === process { self?.entries[process.pid] = nil }
        }
    }

    func adopt(_ process: ChildProcess, as sessionID: String) {
        entries[process.pid]?.sessionID = sessionID
    }

    func retire(_ id: Session.ID, link: any SessionLink) {
        guard let session = bridge.session(id: id) else { return }
        bridge.detach(id, reason: .closed(reason: "quit"))
        guard var entry = entries[session.pid], entry.leaving == nil else { return }
        let (process, timing) = (entry.process, timing)
        let stopping = Task { try await link.abort(id) }
        entry.leaving = Task {
            do {
                try await withDeadline(AgentTimeouts.stop, timing: timing, orThrow: BridgeError.ackTimeout) {
                    try await withTaskCancellationHandler { try await stopping.value } onCancel: { stopping.cancel() }
                }
            } catch {
                Self.log.error("\(session.agent.rawValue, privacy: .public) \(session.sessionID, privacy: .public) 收尾前没能停下这一轮：\(String(describing: error), privacy: .public)")
            }
            await process.stop()
        }
        entries[session.pid] = entry
    }

    func resume(_ sessionID: String, start: @escaping @MainActor (Admission) async throws -> Session.ID) async throws -> Session.ID {
        try await resumptions.resume(sessionID) { [self] in
            let admission = try admission()
            await vacate(sessionID, last: nil)
            return try await start(admission)
        }
    }

    /// `last`：库里记的这个会话最近的进程，可能是上一次运行的 CuePad 起的
    func vacate(_ sessionID: String, last: SessionProcess?) async {
        if let last, entries[last.pid] == nil { await outlast(last) }
        for entry in entries.values where entry.sessionID == sessionID {
            if let leaving = entry.leaving { await leaving.value } else { await entry.process.stop() }
        }
    }

    /// CuePad 没收尾就没了（崩溃、被杀）时留下的：管道断了，它读到 EOF 自己收尾；不收的，照 `ChildProcess.stop()` 的宽限请走。
    private func outlast(_ process: SessionProcess) async {
        for signal in [SIGTERM, SIGKILL] {
            let limit = timing.now().addingTimeInterval(AgentTimeouts.endGrace.seconds)
            while process.isRunning, timing.now() < limit { try? await timing.sleep(.milliseconds(50)) }
            guard process.isRunning else { return }
            killpg(process.pid, signal)
        }
    }

    func stop() -> @concurrent @Sendable () async -> Void {
        if era != nil {
            eras += 1
            era = nil
        }
        let processes = entries.values.map(\.process)
        return { for process in processes { await process.stop() } }
    }
}
#endif
