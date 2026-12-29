import Foundation

/// 只管什么时候存：停手一会儿、离开时、进后台时，一次只写一趟。存什么由 `save` 当场取，这里不留字：留一份，编辑器换上新内容之后它就是旧的。
final class Autosave {
    private static let delay: Duration = .milliseconds(400)

    private let save: () async throws -> Void
    private let onError: (any Error) -> Void
    private var pending = false
    private var timer: Task<Void, Never>?
    private var writing: Task<Void, any Error>?

    init(save: @escaping () async throws -> Void, onError: @escaping (any Error) -> Void) {
        self.save = save
        self.onError = onError
    }

    func changed() {
        pending = true
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            do { try await self.flush() } catch { self.onError(error) }
        }
    }

    func discard() {
        pending = false
        timer?.cancel()
        timer = nil
        writing?.cancel()
    }

    func flush() async throws {
        timer?.cancel()
        timer = nil
        while true {
            if let writing {
                try await writing.value
                continue
            }
            guard pending else { return }
            pending = false
            let save = save
            writing = Task {
                defer { writing = nil }
                do { try await save() } catch {
                    if !Task.isCancelled { pending = true }
                    throw error
                }
            }
        }
    }
}
