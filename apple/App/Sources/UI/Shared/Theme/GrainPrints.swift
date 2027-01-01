import SwiftUI

/// 画好留着大家用的细颗粒小图。一种只画一次：几行同时要的，后来的等先来的那一次画好；要它的那一行走了也照画完，留给别的行。
/// 没画成的不算画过，再来要就再画一回（`GPUWork`）。
@Observable final class GrainPrints<Job: Hashable> {
    private var drawn: [Job: CGImage] = [:]
    @ObservationIgnored private var drawing: [Job: Task<Void, Never>] = [:]
    @ObservationIgnored private let draw: @MainActor (Job) async throws -> CGImage

    init(_ draw: @escaping @MainActor (Job) async throws -> CGImage) { self.draw = draw }

    /// 还没画好的是 nil；要的那一处说 `want`
    subscript(job: Job) -> CGImage? { drawn[job] }

    @discardableResult func want(_ job: Job) -> Task<Void, Never> {
        if let task = drawing[job] {
            if drawn[job] == nil { GPUWork.again() }
            return task
        }
        let task = Task { drawn[job] = try? await draw(job) }
        drawing[job] = task
        return task
    }
}
