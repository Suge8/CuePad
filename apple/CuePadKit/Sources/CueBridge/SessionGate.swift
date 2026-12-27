#if os(macOS)
import Foundation

@MainActor
final class SessionGate {
    private struct Waiter {
        let token: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var generation = 0
    /// 每个会话被叫停过几回：排到了、还没跑起来的也算在叫停之内
    private var aborts: [Session.ID: Int] = [:]
    private var busy: Set<Session.ID> = []
    private var queue: [Session.ID: [Waiter]] = [:]

    func run<T>(_ id: Session.ID, _ body: () async throws -> T) async throws -> T {
        let admitted = (generation: generation, aborts: aborts[id])
        try await enter(id)
        defer { leave(id) }
        guard admitted.generation == generation else { throw CancellationError() }
        guard admitted.aborts == aborts[id] else { throw BridgeError.rejected(.stopped) }
        return try await body()
    }

    func stop() {
        generation += 1
        for id in Array(queue.keys) { drop(id, CancellationError()) }
    }

    func abort(_ id: Session.ID) {
        aborts[id, default: 0] += 1
        drop(id, BridgeError.rejected(.stopped))
    }

    private func drop(_ id: Session.ID, _ error: any Error) {
        for waiter in queue.removeValue(forKey: id) ?? [] { waiter.continuation.resume(throwing: error) }
    }

    private func enter(_ id: Session.ID) async throws {
        guard busy.contains(id) else {
            busy.insert(id)
            return
        }
        let token = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { queue[id, default: []].append(Waiter(token: token, continuation: $0)) }
        } onCancel: {
            Task { @MainActor in self.cancel(token, in: id) }
        }
    }

    private func leave(_ id: Session.ID) {
        guard var waiting = queue[id], !waiting.isEmpty else { return _ = busy.remove(id) }
        let next = waiting.removeFirst()
        queue[id] = waiting.isEmpty ? nil : waiting
        next.continuation.resume()
    }

    private func cancel(_ token: UUID, in id: Session.ID) {
        guard let index = queue[id]?.firstIndex(where: { $0.token == token }) else { return }
        let waiter = queue[id]!.remove(at: index)
        if queue[id]?.isEmpty == true { queue[id] = nil }
        waiter.continuation.resume(throwing: CancellationError())
    }
}
#endif
