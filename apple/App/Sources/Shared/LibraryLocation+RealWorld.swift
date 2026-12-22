import CueStore
#if os(macOS)
import AppKit
#endif

extension LibraryLocation {
    var touchesRealWorld: Bool {
        switch origin {
        case .release: true
        case .development: !Self.releaseInstalled
        case .override: DebugHooks.isolatedTouchesRealWorld(releaseInstalled: Self.releaseInstalled)
        }
    }

    /// 这台 Mac 上装着正式版：LaunchServices 按正式版的 bundle id（`AppIdentity.id`；本机构建自己的是它加 `.dev`，见 Signing.xcconfig）登记的副本里
    /// 有带正式版标记的（`AppIdentity.isRelease`）。装进"应用程序"、~/Applications 或打开过一次的都已登记；拷到别处、从没打开过的找不到，算没装。
    private static let releaseInstalled: Bool = {
        #if os(macOS)
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: AppIdentity.id).contains { AppIdentity.isRelease(at: $0) }
        #else
        false
        #endif
    }()
}
