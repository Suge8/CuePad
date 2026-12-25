import Foundation

/// 这一轮是谁的（`SessionState.turnOpener`），库里只在写会话状态这一处定（`turnOwner`）：
/// - 桥报的是最后落进会话的那句 CuePad 交的话（他、Cue 或别的会话问的），或他在 CuePad 之外说的一句（OpenCode 的别的客户端）；
///   Agent 自己开的轮（交回子代理结果、后台的活做完、重跑、叫醒）桥不换。他或 Cue 的话一报上来就是这一轮的。
/// - 别的会话问的那句借用会话一段（借之前是谁的，问时记进来源，`Loan`）：从它开的那一轮开始算起（落进来时会话还歇着不算，
///   那时的歇下是问之前的），到这一段收尾（`loanEnds`：歇下、出错、被打断；停下来问他、等子代理、审查、压缩都还在这一段里）
///   之后会话又离开那一停（休眠、进程没了也算，`turnLost`）、而不是 CuePad 交的话开的一轮为止。离开那一停多是又开了一轮（出错之后他在失败卡上点的重跑也是，
///   推给他正合适）；他或 Cue 在它歇着时发的 /compact 也会，没开新一轮也还（那条命令算对它说过话，接受这样还）。
///   收尾那一停仍是它的（歇下时发问方读回；不推、不算新回复）。
/// - 还的时候开轮者回到借之前那一条，轮号不变："一轮只问一次"、Cue 能不能插话都回到那时。借之前认不出谁开的就仍认不出。
///   借用期间落进来他或 Cue 的话，这一轮从此是那句的，不再还。
/// - 还了在那句的来源里记下同伴那一段停在哪一停（`Loan.stop`）：桥不知道库还了，之后仍报那句，库认出来不再当新落进来的；
///   发问方读回答截到这一停、按它报，之后那一轮说的不给它。
extension CueStore {
  enum TurnChange: Equatable {
    case keep
    case set(TurnOpener?)
  }

  /// 同伴那一段收尾的停。
  static let loanEnds: Set<WorkState> = [.settled, .error, .interrupted]

  func turnOwner(of content: SessionSnapshot, stored: SessionState?) throws -> TurnChange {
    let current = stored?.turnOpener
    // 库里那一次之后会话离开过那一停：此刻的状态不同（开工，或歇着时压缩），或这一轮的开始更晚（开工、做完、又停下落在一次写入里）。
    // Pi 先报开工、开始时刻在下一次才到，所以只看开始时刻会漏掉。按库里存的精度比：桥报的带微秒，直接比，同一轮会看着更晚
    let moved = content.state != stored?.state.known || content.turnStartedAt.map { $0.stored > (stored?.turnStartedAt ?? .distantPast).stored } ?? false
    if let reported = content.turnOpener, reported != current {
      guard let loan = try askOrigin(reported.delivery)?.loan else { return .set(reported) }
      if !loan.returned { return moved ? .set(reported) : .keep }
    }
    guard moved, let stored, let loan = try returnLoan(leaving: stored) else { return .keep }
    return .set(loan.from)
  }

  /// 不经 `writeSessionState` 改状态的几处（结束会话、进程没了）：会话离开了库里那一停（`stored`），叫它来的那次到此为止（`concludeCall`）；
  /// 同样把同伴那一段还回去，否则答完随任务休眠的，发问方读回答按此刻的"结束了"报。
  func turnLost(from stored: SessionState) throws {
    guard try sessionState(stored.sessionID)?.state != stored.state else { return }
    try concludeCall(of: stored.sessionID, after: stored)
    guard let loan = try returnLoan(leaving: stored) else { return }
    try db.run("UPDATE piSessionStates SET turnDelivery = ?1, turnByCue = ?2 WHERE id = ?3", [loan.from?.delivery, loan.from?.cue, stored.id])
  }

  /// 会话停在收尾的那一停（`loanEnds`）、开轮者是没还的同伴那句：记下这一停，交回还了的借用（开轮者回到 `Loan.from`）。
  private func returnLoan(leaving stored: SessionState) throws -> Loan? {
    guard let current = stored.turnOpener, let ended = stored.state.known, Self.loanEnds.contains(ended),
      let origin = try askOrigin(current.delivery), case .session(let asker, let turn, let over, var loan) = origin, !loan.returned
    else { return nil }
    loan.stop = Loan.Stop(since: stored.stateSince, state: ended)
    let returned = DeliveryOrigin.session(asker, turn: turn, over: over, loan: loan).rawValue
    try db.run("UPDATE deliveryRequests SET origin = ?1, modifiedAt = MAX(modifiedAt + 1, ?2) WHERE id = ?3", [returned, stamp, current.delivery])
    try db.run("UPDATE sendRecords SET origin = ?1, modifiedAt = ?2 WHERE deliveryID = ?3", [returned, stamp, current.delivery])
    return loan
  }

  /// 别的会话问的这句投送的来源。
  func askOrigin(_ delivery: UUID) throws -> DeliveryOrigin? {
    try db.first(
      """
      SELECT origin FROM deliveryRequests WHERE id = ?1 AND origin LIKE \(DeliveryOrigin.askedSQL)
      UNION ALL SELECT origin FROM sendRecords WHERE deliveryID = ?1 AND origin LIKE \(DeliveryOrigin.askedSQL)
      """, [delivery]
    ) { DeliveryOrigin(rawValue: $0.text(0)) } ?? nil
  }

  /// 这条会话是谁的，不算同伴借用的：问别的会话时记进来源（`Loan.from`）。
  func owner(of session: SessionState) throws -> TurnOpener? {
    guard let opener = session.turnOpener, let loan = try askOrigin(opener.delivery)?.loan else { return session.turnOpener }
    return loan.from
  }

  /// Cue 对在跑的会话说话时：库已把这一轮从同伴那句还给了 Cue，桥手里却仍是那句（`reported`）。交回那句，
  /// 桥与扩展见开轮者仍是它（中间没有新话落进来）就照 Cue 开的一轮放它插话（`SessionMessage.cueOver`）；不是这样交回 nil。
  public func cueTakesOver(_ sessionID: String, reported: TurnOpener?) throws -> UUID? {
    guard let reported, try sessionState(sessionID)?.turnOpener?.cue == true, try askOrigin(reported.delivery)?.loan?.returned == true
    else { return nil }
    return reported.delivery
  }
}
