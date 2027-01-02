#if os(iOS)
import CueStore
import Foundation
import Testing
@testable import CuePad

@Suite(.releasesLibraries)
struct IOSTests {
    @Test func 模拟器里App_Group权限生效_库在App自己的容器里_交换文件与偏好在共享容器里() throws {
        let group = try #require(
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppIdentity.appGroup), "模拟器里应能取到 App Group 容器（权限没有生效？）")

        let location = try LibraryLocation.resolve(environment: [:])

        #expect([location.directory, location.caches].allSatisfy { !$0.path.hasPrefix(group.path) })
        #expect(try location.exchange().url.path == group.appending(path: "Library").path)
        #expect(location.preferencesSuite == AppIdentity.appGroup)
    }
}
#endif
