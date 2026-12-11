import Foundation

/// 一份服务的后台跟随：`cancelAll` 之后不再收新的。收尾时还在路上的操作（一次发送写完库才来登记等它被处理）晚到的那一个没人能再取消，
/// 会一直攥着资料库。
final class Followers {
    typealias Body = @MainActor () async -> Void

    private enum Phase {
        case idle
        case running(AsyncStream<Body>.Continuation, Task<Void, Never>)
        case ended
    }

    private var phase = Phase.idle

    func add(_ body: @escaping Body) {
        switch phase {
        case .idle:
            let (bodies, sink) = AsyncStream<Body>.makeStream()
            phase = .running(sink, Task { await Self.run(bodies) })
            sink.yield(body)
        case .running(let sink, _): sink.yield(body)
        case .ended: break
        }
    }

    private static func run(_ bodies: AsyncStream<Body>) async {
        await withDiscardingTaskGroup { group in
            for await next in bodies {
                group.addTask { await next() }
            }
        }
    }

    @discardableResult
    func cancelAll() -> Task<Void, Never>? {
        defer { phase = .ended }
        guard case .running(let sink, let supervisor) = phase else { return nil }
        sink.finish()
        supervisor.cancel()
        return supervisor
    }
}

extension AppServices {
    func follow(_ body: @escaping Followers.Body) {
        tasks.add(body)
    }

    /// 跟着一件后台的事；它出错停下时按 `stopped` 那句报出来（`StartupIssue`），原始错误留给诊断。
    /// `restartable`：`body` 再跑一遍就是把这一块重新起来（每次自己订阅、自己建状态，不接着用上一遍留下的流），报出的那条带"重试"。
    func follow(
        stopping stopped: @escaping @MainActor () -> String, stopsWork: Bool = false, restartable: Bool = false,
        _ body: @escaping @MainActor () async throws -> Void
    ) {
        follow { [weak self] in
            do {
                try await body()
            } catch where !Task.isCancelled {
                guard let self else { return }
                var issue = StartupIssue(stopped(), error, stopsWork: stopsWork)
                if restartable {
                    issue.restart = { [weak self] in self?.follow(stopping: stopped, stopsWork: stopsWork, restartable: true, body) }
                }
                self.reportIssue(issue)
            } catch {}
        }
    }
}
