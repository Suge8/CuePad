import CueStore
import Foundation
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

  @Test(arguments: [false, true])
  func 一台只把重音换了个写法_看着一样字节不同_另一台也改着_最后每台与服务器逐字节一致(phoneEditsBeforePulling: Bool) async throws {
    let (mac, phone) = (devices.mac, devices.phone)
    let old = "café がんばれ".decomposedStringWithCanonicalMapping, new = old.precomposedStringWithCanonicalMapping
    let card = try await mac.store.createCard(body: old + "\n第二句")
    try await devices.sync()
    try await mac.store.updateCard(card.id) { $0.body = new + "\n第二句" }
    try await devices.push(mac)
    if !phoneEditsBeforePulling { try await devices.pull(phone) }
    await nextMillisecond()
    try await phone.store.updateCard(card.id) { $0.body = $0.body.replacing("第二句", with: "手机改的") }
    try await devices.sync()
    let server = try await devices.cloud.records([mac.recordID(card.id)]).first?.encryptedValues["body"] as String?
    for body in [try await mac.store.card(card.id)?.body, try await phone.store.card(card.id)?.body, server] {
      #expect(body.map { Data($0.utf8) } == Data((new + "\n手机改的").utf8))
    }
    #expect(try await phone.store.conflicts().isEmpty)
  }

  @Test func 两台各加了同一行_其中一台又改了别处_那一行只有一份() async throws {
    let (mac, phone) = (devices.mac, devices.phone)
    let card = try await mac.store.createCard(body: script)
    try await devices.sync()
    try await phone.store.updateCard(card.id) { $0.body += "\n4. 都加的" }
    await nextMillisecond()
    try await mac.store.updateCard(card.id) { $0.body = $0.body.replacing("第一句", with: "会话改的") + "\n4. 都加的" }
    try await devices.sync()
    for rig in [mac, phone] {
      #expect(try await rig.store.card(card.id)?.body == "# 脚本\n\n1. 会话改的\n2. 第二句\n3. 第三句\n4. 都加的")
      #expect(try await rig.store.conflicts().isEmpty)
    }
  }
}
