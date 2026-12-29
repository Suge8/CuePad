import CloudKit
import CueStore
@testable import CueSync
import Foundation
import Synchronization
@testable import CuePad

nonisolated final class FakeSync: SyncControlling, Sendable {
    private struct State {
        var started = 0
        var stopped = 0
        var syncNows = 0
    }

    private let state = Mutex(State())
    private let updates: AsyncStream<SyncState>
    private let continuation: AsyncStream<SyncState>.Continuation

    init() { (updates, continuation) = AsyncStream.makeStream() }

    var started: Int { state.withLock { $0.started } }
    var stopped: Int { state.withLock { $0.stopped } }
    var syncNows: Int { state.withLock { $0.syncNows } }

    var stateUpdates: AsyncStream<SyncState> { updates }

    func emit(_ state: SyncState) { continuation.yield(state) }

    func start() async {
        state.withLock { $0.started += 1 }
    }

    func stop() async {
        state.withLock { $0.stopped += 1 }
        for hung in hanging.withLock({ $0.stop() }) { hung.resume() }
    }
    let syncNowHangs = Mutex(false)
    private let hanging = Mutex(Hanging())

    private struct Hanging {
        var stopped = false
        var waiters: [CheckedContinuation<Void, Never>] = []

        mutating func stop() -> [CheckedContinuation<Void, Never>] {
            stopped = true
            defer { waiters = [] }
            return waiters
        }

        mutating func wait(_ waiter: CheckedContinuation<Void, Never>) -> Bool {
            if !stopped { waiters.append(waiter) }
            return !stopped
        }
    }

    @discardableResult func syncNow() async throws -> SyncPullResult {
        state.withLock { $0.syncNows += 1 }
        if syncNowHangs.withLock({ $0 }) {
            await withCheckedContinuation { waiter in
                if !hanging.withLock({ $0.wait(waiter) }) { waiter.resume() }
            }
        }
        return .noData
    }
    let uploads = AsyncStream<String>.makeStream()
    let sendsSucceed = Mutex(true)
    let sendingGate = Mutex<AsyncStream<Void>?>(nil)
    func send(recordNames: Set<String>) async -> Bool {
        if let gate = sendingGate.withLock({ $0 }) { for await _ in gate { break } }
        for name in recordNames.sorted() { uploads.continuation.yield(name) }
        return sendsSucceed.withLock { $0 }
    }
    func push() async {}
    func activated() async {}

    let resolveFails = Mutex(false)
    func resolve(_ resolution: SyncResolution) async throws { if resolveFails.withLock({ $0 }) { throw CKError(.internalError) } }
    func eraseEverything() async throws {}
    var fileTransfers: AsyncStream<[String: FileTransfer]> { AsyncStream { $0.yield([:]) } }
    let fetching = Mutex<(@Sendable (String) async throws -> URL)?>(nil)
    func retryFile(_ key: String) {}
    func fetchFile(_ key: String, _ urgency: FileUrgency, waits: Bool) async throws -> URL {
        guard let fetch = fetching.withLock({ $0 }) else { throw FileFetchFailure.notSyncing }
        return try await fetch(key)
    }
}
