import CueStore
import Foundation
import Testing

@testable import CueSync

/// "有内容"只有一个定义（`hasContent`：正文、置顶、子卡、Cue 定时），跨设备合并、救回删掉的空任务都读它。
@Suite struct CardContentSyncTests {
  let clock = ManualTiming()
  let devices = try! HostAndPhone()
  var mac: Rig { devices.mac }
  var phone: Rig { devices.phone }

  /// 审查 review-sync 第五轮发现 1：手机先置顶了那件空任务（置顶不算空），宿主随后（还没收到置顶）把它收进回收站：合并只看正文，删的那一版更新，置顶的那件没了，回收站里也不列。
  @Test func 宿主收空任务时手机已置顶它_置顶的那件留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    try await phone.store.updateCard(empty) { $0.isPinned = true }
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()

    for rig in [mac, phone] {
      let card = try await rig.store.card(empty)
      let listed = try await rig.store.trashedCards().contains { $0.id == empty }
      #expect(card?.deletedAt == nil, "置顶的那件被收掉了（回收站里列着：\(listed)）")
    }
  }

  /// 审查 review-sync 第五轮发现 3：手机给那件空任务挂了 Cue 定时（有定时不算空），宿主随后（还没收到定时）把它收进回收站：卡这一行手机没改，删的那一版直接盖过来，
  /// 定时挂在一件删掉的卡上照样到点。
  @Test func 宿主收空任务时手机已给它挂定时_那件留着() async throws {
    let empty = try await devices.sessionWithItsTask(timing: clock)
    _ = try await phone.store.noteCueLine("明早看一眼登录页", source: .you, remindAt: Date().addingTimeInterval(3600), task: empty)
    await nextMillisecond()
    _ = try await devices.hostBindsNamedTask()
    try await devices.sync()

    let card = try await mac.store.card(empty)
    let live = try await mac.store.cueScheduleLines(task: empty).count
    #expect(card?.deletedAt == nil, "挂了定时的那件被收进回收站，定时还有 \(live) 条挂在它上面")
  }
}
