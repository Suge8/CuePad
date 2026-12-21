#if os(macOS)
import CueBridge
#endif
import CueStore
import Foundation

extension AppServices {
    func holdsSteps(of session: SessionState) -> Bool {
        #if os(macOS)
        session.hostID == speech.localHost || DebugHooks.demoMac
        #else
        false
        #endif
    }

    /// 在跑那一步的详情随办成写回请求（`DeliveryOutcome.fetched`），回答上的写进回答
    static func fillStep(
        _ request: DeliveryRequest, in store: CueStore, detail: (_ calls: [String], _ session: String) async throws -> ToolCallDetail
    ) async throws -> DeliveryOutcome {
        guard let step = request.step else { throw SendError.unsupportedMode(request.mode.rawValue) }
        while true {
            guard let found = try await store.stepCalls(step) else { throw SendError.stepGone }
            let fetched = try await detail(found.calls, found.session)
            switch try await store.fillStep(step, calls: found.calls, with: fetched, on: request.hostID) {
            case .written: if case .running = step { return .fetched(fetched) } else { return .succeeded }
            case .changed: continue
            case .gone: throw SendError.stepGone
            }
        }
    }

    #if os(macOS)
    static func stepDetail(
        _ calls: [String], of sessionID: String, in store: CueStore, runtimes: [AgentKind: any AgentRuntime]
    ) async throws -> ToolCallDetail {
        guard let indexed = try await store.indexedSession(sessionID) else { throw SendError.sessionFileMissing }
        do {
            guard let runtime = runtimes[indexed.agent] else { return try await ToolCallDetail.read(file: URL(filePath: indexed.path), calls: calls) }
            return try await runtime.stepDetail(calls, of: indexed)
        } catch {
            throw SendError.sessionFileMissing
        }
    }
    #endif

    /// 在跑的一步交回 Mac 取回的详情，并按会话与调用留在内存里（`fetchedStep`）；回答上的一步交回空，详情随回答那条记录同步过来
    func fetchStep(_ item: Int, calls: [String], of message: UUID?, in session: SessionState) async throws -> ToolCallDetail? {
        let result = try await awaitOutcome(onTimeout: SendError.noReply) {
            try await request(on: session.hostID) {
                if let message { try await store.requestStep(item, of: message, in: session) } else { try await store.requestStep(calls: calls, in: session) }
            }
        }
        if let failure = result.failure { throw SendError.notDelivered(failure) }
        guard let reply = result.stepReply else { return nil }
        let size = [reply.command, reply.diff, reply.output].compactMap { $0?.utf8.count }.reduce(0, +)
        fetchedSteps.setObject(FetchedStep(detail: reply), forKey: Self.stepKey(calls, of: session) as NSString, cost: size)
        return reply
    }

    /// 这几次调用上次取回的详情：收起再展开、滚出屏再滚回来不再向 Mac 要一遍（Mac 再传一份、各台设备各下一份）。
    /// 调用变了键就变了，照旧重取；只在内存里，内存紧张时系统清掉
    func fetchedStep(_ calls: [String], of session: SessionState) -> ToolCallDetail? {
        fetchedSteps.object(forKey: Self.stepKey(calls, of: session) as NSString)?.detail
    }

    private static func stepKey(_ calls: [String], of session: SessionState) -> String {
        ([session.sessionID] + calls).joined(separator: "\u{1F}")
    }
}

final class FetchedStep {
    let detail: ToolCallDetail
    init(detail: ToolCallDetail) { self.detail = detail }
}
