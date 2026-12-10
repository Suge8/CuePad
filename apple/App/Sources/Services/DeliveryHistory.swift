#if os(macOS)
import CueStore
import Foundation

extension AppServices {
    func deliveryHistoryFiles() -> AsyncStream<Set<URL>> {
        AsyncStream { continuation in
            let task = Task {
                let signals = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let changes = bridge.changes()
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await _ in changes { signals.continuation.yield() }
                    }
                    group.addTask { [store, hostID] in
                        do {
                            for try await _ in store.observe({ try $0.deliveryHistoryFiles(on: hostID) }) { signals.continuation.yield() }
                        } catch {
                            if !Task.isCancelled { await self.reportIssue(StartupIssue(String(localized: "送达的回执不再核对：发出去的话可能一直显示没确认"), error)) }
                            signals.continuation.finish()
                        }
                    }
                    for await _ in signals.stream {
                        do {
                            let retained = try await store.deliveryHistoryFiles(on: hostID)
                            continuation.yield(Set(bridge.slots.compactMap(\.session.sessionFile)).union(retained))
                        } catch {
                            if !Task.isCancelled { reportIssue(StartupIssue(String(localized: "送达的回执不再核对：发出去的话可能一直显示没确认"), error)) }
                            break
                        }
                    }
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
