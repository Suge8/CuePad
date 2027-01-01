import CueStore
import MetalKit
import OSLog

enum GPUWork {
    private static let log = Logger(subsystem: AppIdentity.id, category: "gpu")
    private static let turns = Turns()

    /// 画到画成为止，不把空图当成画好的交出去。没画成的等下一回（`Turns`）再画，中间不试；画着的时候来的那一回也算。等的时候被取消才抛出。
    static func untilDrawn(_ draw: () async throws -> Void) async throws {
        for await _ in Observations({ turns.now }) {
            do { return try await draw() } catch { log.error("显卡没画成：\(error, privacy: .public)") }
        }
        throw CancellationError()
    }

    /// 有谁来要一张还没画成的：没画成的都再画一回
    static func again() { turns.now += 1 }

    /// 没画成的该画第几回了。回到前台也算一回：iOS 退到后台后系统不让用显卡，交上去的报错、什么都没画，屏上等着它的不会再来要。
    @Observable final class Turns {
        var now = 0

        init() {
            #if os(iOS)
            let returned = UIApplication.didBecomeActiveNotification
            #else
            let returned = NSApplication.didBecomeActiveNotification
            #endif
            NotificationCenter.default.addObserver(forName: returned, object: nil, queue: .main) { _ in MainActor.assumeIsolated { again() } }
        }
    }
}

extension MTLCommandQueue {
    /// 算出一张 `width` × `height` 的图，画成了才返回；`bind` 放参数
    func compute(_ pipeline: MTLComputePipelineState, width: Int, height: Int, _ bind: (MTLComputeCommandEncoder) -> Void) async throws {
        try await GPUWork.untilDrawn {
            let commands = makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipeline)
            bind(encoder)
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
            try await commands.finish()
        }
    }
}

extension MTLCommandBuffer {
    /// 交给显卡，等它画完；没画成时抛出
    func finish() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            addCompletedHandler { @Sendable commands in done.resume(with: commands.error.map(Result.failure) ?? .success(())) }
            commit()
        }
    }
}
