import CloudKit
import CueStore
import Foundation
import Testing

@testable import CueSync

@Suite struct DeviceFlowTests {
  let clock = ManualTiming()
  let mac: Rig
  let phone: Rig
  let cloud: Loopback

  init() throws {
    mac = try Rig()
    phone = try Rig(host: nil)
    cloud = Loopback(a: mac, b: phone)
  }

  @Test func piSessionStateWrittenOnTheMacIsVisibleOnThePhoneAndKeptAsEndedWhenTheSessionEnds() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let question = Question(promptID: "p-1", kind: .select, text: "确认写入？", options: ["是", "否"])
    let recap = Recap(lastPrompt: "修好登录", lastReply: "改好了：\n- 换了令牌", pendingPrompt: "再跑一遍测试")
    let times = SessionTimes(stateSince: Date(timeIntervalSince1970: 2_000), busySince: Date(timeIntervalSince1970: 1_000))
    try await recorder.update(
      sessionID: "s1", state: .waitingForUser, detail: "确认写入？", title: "fix bug", directory: "/Users/me/cuepad", question: question, times: times)
    let said = ChatMessage(sessionID: "s1", entryID: "u1", seq: 2, role: .user, text: "再跑一遍测试", at: Date(timeIntervalSince1970: 3_000), deliveryID: UUID())
    try await mac.store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [said], recap: recap))
    try await cloud.exchange()

    let seen = try #require(try await phone.store.allSessionStates().first)
    #expect(seen.sessionID == "s1" && seen.state == .known(.waitingForUser) && seen.detail == "确认写入？" && seen.title == "fix bug")
    #expect(seen.folder == "cuepad")
    #expect(seen.lastPrompt == recap.lastPrompt && seen.lastReply == recap.lastReply && seen.question == question)
    #expect(seen.pendingPrompt == recap.pendingPrompt)
    #expect(try await phone.store.chatMessages(of: "s1").map { [$0.text, $0.deliveryID?.uuidString] } == [[said.text, said.deliveryID?.uuidString]])
    #expect(seen.stateSince == times.stateSince && seen.busySince == times.busySince)

    try await recorder.update(sessionID: "s1", state: .settled)
    try await cloud.exchange()
    #expect(try await phone.store.allSessionStates().first?.state == .known(.settled))

    try await recorder.end(sessionID: "s1")
    try await cloud.exchange()
    let ended = try #require(try await phone.store.allSessionStates().first)
    #expect(ended.state == .known(.ended) && ended.lastReply == recap.lastReply)
  }

  @Test func defaultProjectsCreatedOfflineOnTwoDevicesMergeIntoOne() async throws {
    try await mac.store.updateProject(Project.defaultID) { $0.name = "收件" }
    let fromMac = try await mac.store.createCard(body: "Mac 上记的")
    let fromPhone = try await phone.store.createCard(body: "手机上记的")
    try await cloud.exchange()
    try await cloud.exchange()

    for rig in [mac, phone] {
      let homes = try await rig.store.projects().filter(\.isDefault)
      #expect(homes.map(\.name) == ["收件"])
      #expect(Set(try await rig.store.cards(in: Project.defaultID).map(\.id)) == [fromMac.id, fromPhone.id])
    }
  }

  @Test func aPreviewAndItsFileTravelToThePhoneAndGoWhenTheMacDropsIt() async throws {
    let source = mac.fixture.directory.appending(path: "demo.html")
    try Data("<h1>登录页</h1>".utf8).write(to: source)
    let preview = try await mac.store.addPreviews([(source, "登录页")], sessionID: "s1")[0].preview
    try await cloud.exchange()

    let seen = try #require(try await phone.store.previews(of: "s1").first)
    #expect(seen == preview)
    #expect(try Data(contentsOf: #require(phone.store.files.fileURL(for: seen.key))) == Data("<h1>登录页</h1>".utf8))

    try await mac.store.pruneMessages(olderThan: 7 * 86_400, now: .now.addingTimeInterval(8 * 86_400))
    try await cloud.exchange()
    #expect(try await phone.store.previews(of: "s1").isEmpty && phone.store.files.fileURL(for: seen.key) == nil)
  }

  @Test func modelChoicesTravelToThePhoneAndTheConfigRequestTravelsBackToTheMac() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let sonnet = ModelOption(key: ModelKey(provider: "anthropic", id: "sonnet"), name: "Sonnet", thinkingLevels: [.off, .low, .medium])
    let opus = ModelOption(key: ModelKey(provider: "anthropic", id: "opus"), name: "Opus", thinkingLevels: [.off, .high], supportsFast: true)
    let compact = SlashCommand(name: "compact", summary: "压缩上下文", source: .known(.builtin))
    try await recorder.update(
      sessionID: "s1", state: .settled, title: "t", directory: "/Users/me/app",
      modelState: ModelState(model: sonnet, thinking: .known(.low), fast: false, models: [sonnet, opus]), commands: [compact])
    try await cloud.exchange()

    let seen = try #require(try await phone.store.allSessionStates().first)
    #expect(seen.model == sonnet && seen.thinking == .known(.low) && seen.fast == false)
    let catalogID = try #require(seen.catalogID)
    let catalog = try #require(try await phone.store.agentCatalog(catalogID))
    #expect(catalog.models == [sonnet, opus] && catalog.commands == [compact])

    let config = SessionConfig(model: opus.key, thinking: .high, fast: true)
    let target = SendTarget(kind: .piSession, name: "t", ref: "s1")
    let made = try await phone.store.requestConfig(config, to: target, on: "mac")
    try await cloud.exchange()
    #expect(try await mac.store.deliveryRequest(made.id)?.config == config)
    try await phone.store.updateCueProfile { $0.fast = true; $0.voice = .known(.hanul) }
    try await cloud.exchange()
    let profile = try await mac.store.cueProfile()
    #expect(profile?.fast == true && profile?.voice == .known(.hanul))
  }

  @Test
  func deliveryRequestTravelsFromPhoneToMacAndTheResultComesBackThenIsCleanedUp() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    let request = try await phone.store.requestDelivery("run this", to: SendTarget(kind: .piSession, name: "fix bug", ref: "s1"), on: "mac")

    try await cloud.exchange()
    _ = try await eventually(mac.store, { try $0.deliveryRequests().first?.status }) { $0 == .known(.succeeded) }
    try await cloud.exchange()
    let back = try #require(try await phone.store.deliveryRequest(request.id))
    #expect(back.status == .known(.succeeded))
    let roundTrip = try #require(back.roundTrip)
    #expect(roundTrip >= .zero && roundTrip < .seconds(60))
    #expect(try await mac.store.deliveryRequest(request.id)?.roundTrip == nil)

    let said = ChatMessage(sessionID: "s1", entryID: "u1", seq: 1, role: .user, text: request.content, at: .now, deliveryID: request.id)
    try await mac.store.writeTranscript(SessionTranscript(sessionID: "s1", messages: [said], recap: Recap()))
    try await cloud.deliver(from: mac, to: phone, lanes: [.live])
    #expect(try await phone.store.deliveryRequest(request.id) != nil)
    try await cloud.exchange()
    #expect(try await phone.store.chatMessages(of: "s1").map(\.deliveryID) == [request.id])
    #expect(try await mac.store.deliveryRequest(request.id) == nil)
    try await cloud.exchange()
    #expect(try await phone.store.deliveryRequest(request.id) == nil)
    await executor.stop()
  }

  @Test
  func anAnswerLineOutlivesItsRequestOnThePhone() async throws {
    let executor = DeliveryExecutor(
      store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }
    ) { _, _ in .succeeded }
    try await executor.start()
    let target = SendTarget(kind: .piSession, name: "fix bug", ref: "s1")
    let mine = try await phone.store.requestAnswer(Answer(promptID: "p-1", value: .option("另存为 feed-full.xml"), question: "要覆盖 public/feed.xml 吗？"), to: target, on: "mac")
    try await cloud.exchange()
    _ = try await eventually(mac.store, { try $0.deliveryRequests().allSatisfy { $0.status == .known(.succeeded) } }) { $0 }
    try await clock.waitForSleeper(until: clock.now.addingTimeInterval(DeliveryExecutor.retention.seconds))
    clock.advance(DeliveryExecutor.retention + .seconds(1))
    _ = try await eventually(mac.store, { try $0.deliveryRequests().count }) { $0 == 0 }
    try await cloud.exchange()

    let lines = try await phone.store.chatMessages(of: "s1")
    #expect(lines.map { [$0.role.rawValue, $0.text, $0.question ?? ""] } == [["answer", "另存为 feed-full.xml", "要覆盖 public/feed.xml 吗？"]])
    #expect(lines.first?.deliveryID == mine.id)
    #expect(try await phone.store.deliveryRequests().isEmpty)
    await executor.stop()
  }

  @Test
  func wordsSaidOfflineReachTheMacAfterRecoveryAndTheReceiptsComeBack() async throws {
    let executor = DeliveryExecutor(store: mac.store, hostID: "mac", timing: clock.timing, onIssue: { Issue.record("\($0)") }) { _, _ in .succeeded }
    try await executor.start()
    _ = try await phone.store.updateCueProfile {
      $0.hostID = "mac"
      $0.enabledAt = .now
    }
    let request = try await phone.store.requestDelivery("改完再跑一遍", to: SendTarget(kind: .piSession, name: "fix bug", ref: "s1"), on: "mac")
    let message = try await phone.store.addCueMessage(.you, text: "在吗")
    let sender = RecordSender(uploader: Offline(), coordinator: phone.coordinator)
    await sender.start()
    for id in [request.id, message.id] { #expect(await !sender.send([phone.id(id)])) }
    await sender.stop()

    #expect(await phone.coordinator.status == .offline)
    #expect(try await mac.store.deliveryRequest(request.id) == nil)

    try await cloud.exchange()
    _ = try await eventually(mac.store, { try $0.deliveryRequest(request.id)?.status }) { $0 == .known(.succeeded) }
    try await mac.store.markCueMessagesDelivered([message.id])
    try await cloud.exchange()

    let back = try #require(try await phone.store.deliveryRequest(request.id))
    let heard = try #require(try await phone.store.cueMessages().first { $0.id == message.id })
    #expect(Speech.trip(back, at: .always()) == .delivered)
    #expect(Speech.trip(said: heard.createdAt, delivered: heard.deliveredAt, reachedServer: heard.reachedServer, host: "mac", at: .always()) == .delivered)
    #expect(await phone.coordinator.status == .idle)
    await executor.stop()
  }

  private struct Offline: RecordUploader {
    func upload(saving records: [CKRecord], deleting ids: [CKRecord.ID]) async throws -> SentRecords { throw CKError(.networkUnavailable) }
    func saveZone() async throws { throw CKError(.networkUnavailable) }
  }

  @Test func sessionsReportingTheSameModelListShareOneThatStateChangesDoNotResend() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    let options = (0..<300).map { ModelOption(key: ModelKey(provider: "p", id: "model-\($0)-with-a-long-identifier"), name: "Model \($0)", thinkingLevels: [.off, .high]) }
    let models = ModelState(model: options[0], models: options)
    try await recorder.update(sessionID: "s1", state: .thinking, title: "t", directory: "/Users/me/app", modelState: models)
    try await recorder.update(sessionID: "s2", state: .thinking, title: "u", directory: "/Users/me/app", modelState: models)
    let scoped = ModelState(model: options[0], models: Array(options.prefix(2)))
    try await recorder.update(sessionID: "s3", state: .thinking, title: "v", directory: "/Users/me/app", modelState: scoped)
    try await cloud.exchange()
    let states = Dictionary(uniqueKeysWithValues: try await phone.store.allSessionStates().map { ($0.sessionID, $0.catalogID) })
    let shared = try #require(states["s1"] ?? nil)
    #expect(states["s2"] == shared && states["s3"] != shared)
    let own = try #require(states["s3"] ?? nil)
    #expect(try await phone.store.agentCatalog(own)?.models == scoped.models)

    try await recorder.update(sessionID: "s1", state: .settled, detail: "做完了")
    let pending = try await mac.reconcileDelta().saves
    #expect(!pending.contains(mac.id(shared)))
    try await cloud.exchange()

    let seen = try #require(try await phone.store.allSessionStates().first { $0.sessionID == "s1" })
    #expect(seen.state == .known(.settled) && seen.detail == "做完了")
    #expect(try await phone.store.agentCatalog(shared)?.models.count == 300)

    try await recorder.end(sessionID: "s1")
    try await recorder.end(sessionID: "s2")
    try await cloud.exchange()
    #expect(try await phone.store.agentCatalog(shared)?.models.count == 300)

    try await recorder.exited(sessionID: "s1", spoke: false)
    try await recorder.exited(sessionID: "s2", spoke: false)
    try await cloud.exchange()
    #expect(try await phone.store.agentCatalog(shared) == nil)
  }

  /// 手机对一条还没有任务的会话说话：空任务与这句话在手机上是同一次写入，但投送走实时通道、任务卡走后台通道，分两次上传。
  /// Mac 先拉到这句话、叫醒会话写下活着的状态时卡还没到，会自己再补一件；两件都到齐后两边收成同一件。
  @Test func aSessionWokenBeforeThePhonesTaskArrivesEndsUpWithOneTask() async throws {
    let recorder = StateRecorder(store: mac.store, hostID: "mac", timing: clock.timing)
    try await recorder.update(sessionID: "s1", state: .ended, title: "旧会话")
    try await cloud.exchange()

    _ = try await phone.store.requestDelivery("再看看", to: SendTarget(kind: .piSession, name: "旧会话", ref: "s1"), on: "mac")
    let fromPhone = try #require(try await phone.store.sessionOwners(["s1"])["s1"]?.task.id, "手机说话时就建了任务")
    try await cloud.deliver(from: phone, to: mac, lanes: [.live])
    #expect(try await mac.store.sessionOwners(["s1"])["s1"] == nil, "话先到，卡还没到")

    try await recorder.update(sessionID: "s1", state: .thinking)
    let fromMac = try #require(try await mac.store.sessionOwners(["s1"])["s1"]?.task.id, "Mac 叫醒它时自己补了一件")
    #expect(fromMac != fromPhone)

    try await cloud.exchange()
    try await cloud.exchange()
    let kept = [fromMac, fromPhone].min { $0.uuidString.lowercased() < $1.uuidString.lowercased() }
    for rig in [mac, phone] {
      let open = try await rig.store.tasks(.todo, .inProgress).flatMap(\.tasks).filter { $0.piSessionID == "s1" }
      #expect(open.map(\.id) == [kept], "两边收成同一件")
      #expect(try await rig.store.deliveryRequests().allSatisfy { $0.mode != .known(.end) }, "收掉多的那件不让会话休眠")
    }
  }
}
