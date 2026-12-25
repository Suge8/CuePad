#if os(iOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct IOSTests {
    @Test func 模拟器里App_Group权限生效_真实位置在共享容器里_偏好用该组的套件() throws {
        guard case .appGroup(let container) = LibraryLocation.Base.platform else {
            Issue.record("iOS 的存储应是 App Group")
            return
        }
        let root = try #require(container, "模拟器里应能取到 App Group 容器（权限没有生效？）")

        let location = try LibraryLocation.resolve(environment: [:])

        #expect(location.directory.path.hasPrefix(root.path))
        #expect(location.preferencesSuite == AppIdentity.appGroup)
    }
}
#endif
