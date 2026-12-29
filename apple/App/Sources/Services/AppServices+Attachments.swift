import CueStore
import CueSync
import Foundation

extension AppServices {
    func original(_ key: String, _ urgency: FileUrgency, waits: Bool = true) async throws -> URL {
        if let url = await store.files.used(key) { return url }
        return try await syncing.fetchFile(key, urgency, waits: waits)
    }

    func startThumbs() {
        follow(stopping: { String(localized: "图片与视频的预览图已停止更新") }, restartable: true) { [thumbs] in try await thumbs.follow() }
        follow(stopping: { String(localized: "图片与视频的预览图已停止更新") }, restartable: true) { [store] in try await store.fillThumbs() }
    }
}
