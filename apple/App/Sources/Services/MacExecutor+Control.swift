#if os(macOS)
import CueBridge
import CueStore

extension MacExecutor {
    private typealias Job = @MainActor () async throws -> Void

    func end(_ request: DeliveryRequest) async throws {
        let ref = try sessionID(of: request.target)
        let end: Job = { [bridge, recorder] in
            if let live = bridge.session(sessionID: ref) { try await bridge.end(live.id) }
            try await recorder.end(sessionID: ref, confirming: request.coveredEndRequests)
        }
        if request.end == .explicit { try await halt(ref, end) } else { try await end() }
    }

    func stop(_ target: SendTarget) async throws {
        let ref = try sessionID(of: target)
        try await store.cutCalls(to: ref)
        try await halt(ref) { [bridge] in if let live = bridge.session(sessionID: ref) { try await bridge.abort(live.id) } }
    }

    /// 停下、点名结束一条会话：它叫来帮忙的没人等了，同时停，它卡住没回应时也停得下。停的途中它又叫了的，停完再收一次。
    private func halt(_ caller: String, _ stop: @escaping Job) async throws {
        try await all([stop, { [self] in try await stopHelpers(of: caller) }])
        try await stopHelpers(of: caller)
    }

    /// 只停此刻正照着它那句做的：他直接对帮手说的那一轮是他的，照做。
    private func stopHelpers(of caller: String) async throws {
        let calls = try await store.cutCalls(by: caller)
        let helpers = bridge.sessions.filter { $0.turnOpener.map { calls.contains($0.delivery) } == true }.map(\.id)
        try await all(helpers.map { id in { [bridge] in try await bridge.abort(id) } })
    }

    /// 同时做，一个卡住、失败不耽误别的；都做完了再抛头一个失败。
    private func all(_ jobs: [Job]) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for job in jobs { group.addTask { try await job() } }
            var failure: (any Error)?
            while let result = await group.nextResult() { if case .failure(let error) = result { failure = failure ?? error } }
            if let failure { throw failure }
        }
    }

    /// 接着出错的那一轮重试（不写发送记录）：出错的会话在桥上才有这一轮，已结束的不唤醒（唤醒后的进程没有出错的状态，扩展不重跑）。
    func retry(_ target: SendTarget) async throws {
        guard let id = bridge.session(sessionID: try sessionID(of: target))?.id else { throw SendError.sessionNotOnThisMac(target.name) }
        try await bridge.retry(id)
    }

    func sessionID(of target: SendTarget) throws -> String {
        guard target.kind == .known(.piSession) else { throw SendError.unsupportedTarget(target.name) }
        guard let ref = target.ref else { throw SendError.sessionNotOnThisMac(target.name) }
        return ref
    }

}
#endif
