import CueStore
import CueText
import Foundation

extension CueTools {
  static let agents = AgentKind.allCases.map(\.rawValue).joined(separator: " / ")

  func say(_ args: Args) async throws -> Result {
    let target = try await speaker(args)
    let host = try await host()
    let config = try await config(args, of: target.session, host: host)
    let switched = config.map { "先换成 " + [$0.model.map { "\($0.provider)/\($0.id)" }, $0.thinking?.rawValue].compactMap { $0 }.joined(separator: " ") + "，再" } ?? ""
    let text = try args.required("text"), awaited = try await store.awaited(by: target.session)
    let request = try await store.speak(
      text, to: target.session, card: target.card, config: config, host: host, answering: try await answering(args, in: target.session), cue: true)
    var what = request.mode == .known(.answer) ? "\(switched)回答\(target.label)的提问" : "\(switched)对\(target.label)说"
    if case .option(let option)? = request.answer?.value, Self.saidMore(text, than: option) { what += "（按开头的选项「\(option)」作答，后面的话没送）" }
    let result = try await spoken(request, what, tail: target.short, from: host)
    guard let awaited, request.mode == .known(.send) else { return result }
    return Result(text: "\(result.text)\n它原来在等\(CueEnvelope.sessionName(awaited))，你说了这句就不等了；还要它等就再 \(TaskAction.wait.rawValue)。", isError: result.isError)
  }

  /// Cue 带回的是它看过的那一问的短标识（`Question.tag`）：正是会话此刻这一问就换成它的 `promptID`，
  /// 否则原样交给 `CueStore.speak`，对不上由它拒绝并给出现在的这一问。
  private func answering(_ args: Args, in session: String) async throws -> String? {
    guard let tag = args.string("question") else { return nil }
    let current = try await store.sessionItems(sessionIDs: [session])[session]?.state.answerableQuestion
    return current?.tag == tag ? current?.promptID : tag
  }

  private static func saidMore(_ text: String, than option: String) -> Bool {
    let value = CueFormat.plainText(text).trimmingCharacters(in: .whitespacesAndNewlines)
    return Int(value) == nil && value.caseInsensitiveCompare(option) != .orderedSame
  }

  /// `card`：会话手上没做完的那件。对会话说话时它随之回到进行中，给 task 还是给 session 都一样。
  func speaker(_ args: Args) async throws -> (session: String, card: UUID?, label: String, short: String) {
    let leaf: Card
    switch try await references.place(args) {
    case .session(let session)?:
      let held = try await store.sessionOwners([session.sessionID])[session.sessionID]?.leaf
      return (session.sessionID, held?.completedAt == nil ? held?.id : nil, "会话「\(session.title)」", session.shortID)
    case .task(let card)?: leaf = try await store.workingLeaf(of: card.id)
    case nil: throw Failure("要给 task 或 session")
    }
    return (try await store.leafSession(leaf.id), leaf.id, "\(try await quoted(leaf))的会话", leaf.id.shortID)
  }

  func spoken(_ request: DeliveryRequest, _ what: String, tail short: String, from host: String) async throws -> Result {
    let latest = try await settled(request)
    let moment = Speech.Moment.always(localHost: host)
    switch Speech.trip(latest, at: moment) {
    case .preparing(let reason):
      return Self.result(of: request, "\(what)：\(reason)。这是原请求，不要重复发送。", short)
    case .delivered:
      return Self.result(of: request, "\(what)：已送达。", short)
    case .failed(.reported(let reason)):
      return Self.result(of: request, "\(what)：没送到——\(reason)", short, failed: true)
    case .sending, .sent, .unconfirmed:
      return Self.result(of: request, "\(what)：送达尚未确认，可能已经执行；不要自动重发。若收到后续回执或消息，再据实判断。", short)
    }
  }

  /// 交代出去的一条请求怎么样了：都带着它的编号，值班凭它认出 Cue 当场就知道没办成的（`markTold`）。
  static func result(of request: DeliveryRequest, _ text: String, _ short: String, failed: Bool = false) -> Result {
    Result(text: "\(text)（\(short)）\n\(CueToolReceipt(.request, request.id).mark)", isError: failed)
  }

  /// Pi 收到停止就回受理，会话随后才停：看会话自己停没停，不看请求办成没有。
  func stopped(_ request: DeliveryRequest, _ target: (session: String, card: UUID?, label: String, short: String)) async throws -> Result {
    let halted = try await within(request) { [store] in
      let halts = store.observe { store -> Halt in
        if let state = try store.sessionState(target.session)?.state, !state.isWorking { return .stopped }
        guard let latest = try store.latest(of: request), !latest.isOpen, latest.status != .known(.succeeded) else { return .running }
        return .failed(latest.reason?.text ?? DeliveryRequest.unexplainedFailure)
      }
      for try await halt in halts where halt != .running { return halt }
      throw CancellationError()
    }
    switch halted {
    case .stopped: return Self.result(of: request, "\(target.label)的这一轮停下了。", target.short)
    case .failed(let reason): return Self.result(of: request, "没能停下\(target.label)的这一轮：\(reason)", target.short, failed: true)
    case .running, nil: return Self.result(of: request, "已请\(target.label)停下这一轮，还没停。", target.short)
    }
  }

  private enum Halt: Equatable { case running, stopped, failed(String) }

  private func settled(_ request: DeliveryRequest) async throws -> DeliveryRequest {
    if let done = try await within(request, { [store] in try await store.outcome(of: request) }) { return done }
    return try await store.latest(of: request) ?? request
  }

  /// 从请求写下起至多等 `wait` 秒，没等到是 nil。
  private func within<T: Sendable>(_ request: DeliveryRequest, _ outcome: @escaping @Sendable () async throws -> T) async throws -> T? {
    let left = wait - store.timing.now().timeIntervalSince(request.createdAt)
    return try await withThrowingTaskGroup(of: T?.self) { group in
      group.addTask { try await outcome() }
      group.addTask {
        if left > 0 { try await Task.sleep(for: .seconds(left)) }
        return nil
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }

  private func config(_ args: Args, of session: String, host: String) async throws -> SessionConfig? {
    let effort = try Self.effort(args)
    guard let raw = args.string("model") else { return effort.map { SessionConfig(thinking: $0) } }
    let agent = try await store.sessionItems(sessionIDs: [session])[session]?.state.agent.known
    return SessionConfig(model: try await store.cueModelKey(raw, of: agent ?? .pi, host: host, session: session), thinking: effort)
  }
}
