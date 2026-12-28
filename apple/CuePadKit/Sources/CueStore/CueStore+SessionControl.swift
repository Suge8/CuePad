import CueText
import Foundation

extension CueStore {
  /// `answering` 是说话的人看着的那一问（`Question.promptID`）：会话此刻问的正是它，这句就是答案；
  /// 问的已经换了（或那一问已不在、或没看着哪一问却在问）就不发，报 `questionChanged`，带上现在的这一问（`stillAsked`）。
  /// `picks` 是在卡上选好的（`AnswerValue.pick`；能选几项的有几个，其余只有一个），`content` 是另外写的那句（没写就是空的）：
  /// 只能选一项的两样都有时，合成一段他自己写的回答，不丢哪一样。
  public func speak(
    _ content: String, to sessionID: String, name: String = "", card: UUID? = nil, config: SessionConfig? = nil,
    host: String, answering: String? = nil, picks: [String] = [], cue: Bool = false, id: UUID = UUID()
  ) throws -> DeliveryRequest {
    try write {
      let session = try sessionTarget(sessionID, name: name)
      var answer: Answer?
      if let state = session.state, let question = try stillAsked(answering, in: state), let promptID = question.promptID, let kind = question.kind.known {
        if cue {
          guard try cueAssignment().reaches(state, at: stamp) else { throw CueStoreError.questionIsHis(state.title) }
          try requireRuntime(state)
        }
        let value = CueFormat.plainText(content).trimmingCharacters(in: .whitespacesAndNewlines)
        guard picks.isEmpty || value.isEmpty || question.acceptsText else { throw CueStoreError.invalidAnswer(question.options) }
        let parts = picks + (value.isEmpty ? [] : [value])
        let said = !picks.isEmpty && question.multiple == true ? .options(parts) : try Self.answerValue(parts.joined(separator: "\n"), to: question, kind, leading: cue)
        answer = Answer(promptID: promptID, value: said, question: question.text)
      }
      try requestConfig(config, in: session, host: host, cue: cue)
      if let answer {
        return try insertDelivery(answer.stored, to: session.target, on: session.host(or: host), mode: .answer, card: card, origin: cue ? .cue : nil, id: id)
      }
      return try say(content, to: session, card: card, host: host, cue: cue, id: id)
    }
  }

  public func leafSession(_ leaf: UUID) throws -> String {
    let card = try requireLeaf(leaf)
    guard let sessionID = card.piSessionID else {
      if try !launchingLeaves([leaf]).isEmpty { throw CueStoreError.launching(try label(of: card)) }
      if try !sendingLeaves([leaf]).isEmpty { throw CueStoreError.sending(try label(of: card)) }
      throw CueStoreError.noSession(try label(of: card))
    }
    return sessionID
  }

  private func requestConfig(_ config: SessionConfig?, in session: SessionTarget, host: String, cue: Bool) throws {
    guard let config else { return }
    guard session.state != nil else { throw CueStoreError.cannotChangeModel(session.target.name) }
    _ = try insertDelivery(config.stored, to: session.target, on: session.host(or: host), mode: .config, origin: cue ? .cue : nil)
  }

  /// 换一条睡着的会话的模型、思考强度与加速：不为这个叫醒它，改在记录上（各处显示的就是它），记下醒来要换上（`wakeConfig`）。
  /// 交回办没办：有进程的（包括 CuePad 刚重开、还没接回来的）要它自己换。
  public func configureAsleep(_ config: SessionConfig, session sessionID: String) throws -> Bool {
    try write {
      guard let session = try sessionState(sessionID), try process(of: sessionID) == nil else { return false }
      let model = try config.model.map { key in try catalog(of: session)?.models.option(key) ?? ModelOption(key: key, name: key.id, thinkingLevels: []) }
      try db.run(
        "UPDATE piSessionStates SET model = ?, thinking = ?, fast = ?, wakeConfig = ?, modifiedAt = ? WHERE id = ?",
        [model ?? session.model, config.thinking.map(Open.known) ?? session.thinking, config.fast ?? session.fast,
         (try storedWakeConfig(sessionID)?.then(config) ?? config).stored, stamp, session.id])
      return true
    }
  }

  /// 他在它睡着时选的，叫醒它时换上（`Bridge.wake`）。有它就还不算醒：醒了、第一次记下状态时清掉（`writeSessionState`）。
  public func wakeConfig(of sessionID: String) throws -> SessionConfig? {
    guard var config = try storedWakeConfig(sessionID) else { return nil }
    // 先开了加速、又换成不支持加速的模型
    if try sessionState(sessionID)?.model?.supportsFast != true { config.fast = nil }
    return config
  }

  /// 重开 CuePad 时欠着没换的（`Bridge.hold`）。启动时在主线程上同步读，同 `launchMac`。
  public nonisolated func sessionsAwaitingConfig() throws -> [String] {
    try queue!.sync { try assumeIsolated { try $0.db.query("SELECT sessionID FROM piSessionStates WHERE wakeConfig IS NOT NULL") { $0.text(0) } } }
  }

  private func storedWakeConfig(_ sessionID: String) throws -> SessionConfig? {
    try db.first("SELECT wakeConfig FROM piSessionStates WHERE id = ?", [SessionState.recordID(sessionID: sessionID)]) { $0.textOrNil(0) }?
      .flatMap(SessionConfig.init(stored:))
  }

  func say(_ content: String, to session: SessionTarget, card: UUID?, host: String, cue: Bool, id: UUID = UUID()) throws -> DeliveryRequest {
    if cue {
      guard let state = session.state else { throw CueStoreError.sessionUnconfirmed(session.target.name) }
      try checkCueCanSpeak(in: state)
    }
    return try insertDelivery(content, to: session.target, on: session.host(or: host), mode: .send, card: card, origin: cue ? .cue : nil, id: id)
  }

  private static func answerValue(_ value: String, to question: Question, _ kind: QuestionKind, leading: Bool) throws -> AnswerValue {
    let options = question.options
    func option(_ said: String) -> String? {
      options.first { $0 == said } ?? options.first { $0.caseInsensitiveCompare(said) == .orderedSame }
        ?? Int(said).flatMap { options.indices.contains($0 - 1) ? options[$0 - 1] : nil }
    }
    switch kind {
    case .text: return .text(value)
    case .select:
      if let hit = option(value) { return .option(hit) }
      if question.multiple == true {
        let said = value.split { "、，,;；\n".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }, picked = said.compactMap(option)
        if !said.isEmpty, picked.count == said.count { return .options(options.filter(picked.contains)) }
      }
      if question.allowsOther, !value.isEmpty { return .text(value) }
      let opening = options.filter { option in
        guard leading, question.multiple != true, !option.isEmpty, value.count > option.count, value.lowercased().hasPrefix(option.lowercased()) else { return false }
        let next = value[value.index(value.startIndex, offsetBy: option.count)]
        return next.isWhitespace || next.isPunctuation
      }
      if opening.count == 1 { return .option(opening[0]) }
      throw CueStoreError.invalidAnswer(options)
    case .confirm:
      switch value.lowercased() {
      case "yes", "y", "true", "是", "好", "确认", "ok": return .confirmed(true)
      case "no", "n", "false", "否", "不", "取消": return .confirmed(false)
      default: throw CueStoreError.invalidAnswer(["是", "否"])
      }
    }
  }

  public func stopSession(_ sessionID: String, host: String, cue: Bool = false) throws -> DeliveryRequest {
    try write { try requestSessionStop(sessionID, host: host, cue: cue) }
  }

  func requestSessionStop(_ sessionID: String, host: String, cue: Bool = false) throws -> DeliveryRequest {
    let session = try sessionTarget(sessionID, name: "")
    if cue, let state = session.state { try requireRuntime(state) }
    guard session.state?.canStop == true else { throw CueStoreError.cannotStop(session.target.name) }
    return try requestControl(.stop, of: session.target, on: session.host(or: host), cue: cue)
  }

  public func endIdleSession(_ sessionID: String) throws -> DeliveryRequest? {
    try write {
      guard let state = try sessionState(sessionID) else { throw CueStoreError.notFound }
      if state.state == .known(.ended) {
        guard try deliveryRequests(toSession: sessionID).contains(where: \.isEnding) else { return nil }
      }
      let need = try need(of: state)
      guard try need == .sleep || need == .wait && state.waitsForCue(cueDuty()) && !talking(to: state) else { throw CueStoreError.sessionInUse(state.title) }
      return try requestControl(
        .end, of: SendTarget(kind: .piSession, name: state.title, ref: sessionID), on: state.hostID, cue: true, content: DeliveryRequest.EndKind.explicit.stored)
    }
  }

  struct SessionTarget {
    var target: SendTarget
    var state: SessionState?

    func host(or initiator: String?) -> String? { state?.hostID ?? initiator }
    func host(or initiator: String) -> String { state?.hostID ?? initiator }
  }

  /// 作答只给仍挂着的那一问：看着的那一问（`promptID`）就是会话此刻问的，返回它；没看着哪一问、会话也没在问，返回 nil；
  /// 其余都是看着的和此刻问的对不上，不答。写作答的都经过 `insertDelivery`，它对每一条作答都核一遍。
  func stillAsked(_ promptID: String?, in state: SessionState?) throws -> Question? {
    let current = state?.answerableQuestion
    guard current?.promptID == promptID else { throw CueStoreError.questionChanged(state?.title ?? "", now: current) }
    return current
  }

  func sessionTarget(_ sessionID: String, name: String) throws -> SessionTarget {
    let state = try find(SessionState.self, SessionState.recordID(sessionID: sessionID))
    return SessionTarget(target: SendTarget(kind: .piSession, name: state?.title ?? name, ref: sessionID), state: state)
  }
}
