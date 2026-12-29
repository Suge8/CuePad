import CueStore
import Testing

@testable import CueSync

/// 两台差不多同时改同一张卡的正文：改的不是同一处就都在，改到同一处的另一份留在「两个版本」，哪边写的字都不丢。
@Suite struct TextMergeSyncTests {
  let devices = try! HostAndPhone()
  let script = "# 脚本\n\n1. 第一句\n2. 第二句\n3. 第三句"

  @Test(arguments: [false, true])
  func 两台改了不同的句子_都在_不多出两个版本(phoneFirst: Bool) async throws {
    let (mac, phone) = (devices.mac, devices.phone)
    let card = try await mac.store.createCard(body: script)
    try await devices.sync()
    _ = try await phone.store.saveBody("# 脚本\n\n1. 手机改的\n2. 第二句\n3. 第三句", of: card.id, from: script)
    await nextMillisecond()
    try await mac.store.updateCard(card.id) { $0.body = "# 脚本\n\n1. 第一句\n2. 第二句\n3. 第三句\n4. 会话加的" }
    if phoneFirst { try await devices.push(phone) }
    try await devices.sync()
    for rig in [mac, phone] {
      #expect(try await rig.store.card(card.id)?.body == "# 脚本\n\n1. 手机改的\n2. 第二句\n3. 第三句\n4. 会话加的")
      #expect(try await rig.store.conflicts().isEmpty)
    }
  }

  @Test func 两台改了同一句_一份在卡上_另一份在两个版本里() async throws {
    let (mac, phone) = (devices.mac, devices.phone)
    let card = try await mac.store.createCard(body: script)
    try await devices.sync()
    let texts = ["# 脚本\n\n1. 手机改的\n2. 第二句\n3. 第三句", "# 脚本\n\n1. 会话改的\n2. 第二句\n3. 第三句"]
    try await phone.store.updateCard(card.id) { $0.body = texts[0] }
    await nextMillisecond()
    try await mac.store.updateCard(card.id) { $0.body = texts[1] }
    try await devices.sync()
    for rig in [mac, phone] {
      let conflict = try #require(try await rig.store.conflicts().first)
      #expect(Set([conflict.original.body, conflict.copy.body]) == Set(texts))
    }
  }
}
