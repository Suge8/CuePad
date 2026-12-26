#if DEBUG
import CueStore
import Foundation

extension DebugScene {
    /// `-CuePadCrowd <个数>`：默认项目里再写这么多条都在工作的会话、各挂一件任务，量几十颗状态记号同时动的开销、看整列的浪；Mac 上顺带在会话条里展开那个项目。
    static func seedCrowd(_ services: AppServices) async {
        guard args.crowd > 0 else { return }
        #if os(macOS)
        services.settings.railOpenProjects.insert(Project.defaultID)
        #endif
        await running("一群在工作的会话") {
            let recorder = demoRecorder(services.store)
            for index in 0..<args.crowd {
                let since = Date.now.addingTimeInterval(-Double((index * 37) % 50 + 1) * 60)
                let id = "crowd-\(index)", title = crowdTitles[index % crowdTitles.count] + " \(index + 1)"
                let seeded = try await services.store.sessionItems(sessionIDs: [id])[id] != nil
                _ = try await recorder.update(
                    sessionID: id, state: index.isMultiple(of: 2) ? .thinking : .tool, title: title,
                    directory: "crowd", times: SessionTimes(stateSince: since, busySince: since))
                if !seeded { _ = try await services.store.createTask(title, session: id) }
            }
        }
    }

    private static let crowdTitles = [
        "接口限流", "暗色主题对比度", "离线缓存", "崩溃上报去重", "搜索高亮", "图片懒加载", "支付回调重试", "日志脱敏", "首屏骨架", "拖拽排序",
    ]

    /// `-CuePadStateTour <会话名>`：这条会话每 2.5 秒换一次状态：工作中 → 等你回答 → 空闲，一直循环，看状态记号换得连不连贯。
    static func stateTourIfAsked(_ store: CueStore) async {
        guard let session = args.driveOpts.stateTour else { return }
        await running("状态换来换去") {
            let recorder = demoRecorder(store)
            while !Task.isCancelled {
                for state in [WorkState.thinking, .waitingForUser, .settled] {
                    _ = try await recorder.update(sessionID: session, state: state, title: session)
                    await Task.wait(for: .seconds(2.5))
                }
            }
        }
    }
}
#endif
