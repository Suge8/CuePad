#if os(macOS)
import CueStore
import Foundation
import OSLog

nonisolated enum ShutdownSteps {
    struct UploadUnconfirmed: Error, LocalizedError {
        var errorDescription: String? { "本地记录已写下，但尚未确认云端已接受上传" }
    }

    private enum Event: Sendable {
        case finished(String, String?)
        case deadline
    }

    @concurrent
    static func run(_ steps: [AppServices.HaltStep], within limit: Duration) async {
        guard !steps.isEmpty else { return }
        let (events, event) = AsyncStream<Event>.makeStream()
        let jobs: [Task<Void, Never>] = steps.map { step in
            Task {
                do {
                    try await step.run()
                    event.yield(.finished(step.name, nil))
                } catch {
                    event.yield(.finished(step.name, error.localizedDescription))
                }
            }
        }
        let timer = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            event.yield(.deadline)
        }
        defer {
            timer.cancel()
            for job in jobs { job.cancel() }
            event.finish()
        }
        let log = Logger(subsystem: AppIdentity.id, category: "shutdown")
        var pending = Set(steps.map(\.name))
        for await next in events {
            switch next {
            case .finished(let component, let reason):
                pending.remove(component)
                if let reason { log.error("退出收尾：\(component, privacy: .public) 未完成：\(reason, privacy: .public)") }
                if pending.isEmpty { return }
            case .deadline:
                for step in steps where pending.contains(step.name) {
                    log.error("退出收尾：\(step.name, privacy: .public) 没在 \(limit, privacy: .public) 内结束，已放行退出")
                }
                return
            }
        }
    }
}
#endif
