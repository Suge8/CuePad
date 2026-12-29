import CueStore
import MetalKit
import OSLog

enum GPUWork {
    private static let log = Logger(subsystem: AppIdentity.id, category: "gpu")
    #if os(iOS)
    private static let returned = UIApplication.didBecomeActiveNotification
    #else
    private static let returned = NSApplication.didBecomeActiveNotification
    #endif

    /// 画到画成为止，不把空图当成画好的交出去。iOS 退到后台后系统不让用显卡，交上去的报错、什么都没画：每回到前台一次再画一次，中间不试。
    /// 交上去之前就开始听：画坏与得知画坏之间回到了前台也不漏。等的时候被取消才抛出。
    static func untilDrawn(_ draw: () async throws -> Void) async throws {
        var returns = NotificationCenter.default.notifications(named: returned).map { _ in }.makeAsyncIterator()
        while true {
            do { return try await draw() } catch { log.error("显卡没画成：\(error, privacy: .public)") }
            guard await returns.next(isolation: #isolation) != nil else { throw CancellationError() }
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
