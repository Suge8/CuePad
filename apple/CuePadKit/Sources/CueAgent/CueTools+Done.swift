import CueStore
import CueText
import Foundation

extension CueTools {
  func done(_ args: Args) async throws -> Result {
    _ = try await host()
    if args.string("task") == nil, let ref = args.string("session") {
      guard case .session(let session) = try await references.sessionRef(ref) else {
        throw Failure("「\(ref)」是任务的编号：做完任务给 task；收掉会话给 session 写会话的 id（peek 里有）")
      }
      let ended = try await store.endIdleSession(session.sessionID) != nil
      return .ok((ended ? "已请会话「\(session.title)」结束" : "会话「\(session.title)」早已结束") + "。（\(session.shortID)）")
    }
    let card = try await references.task(args.required("task"))
    let reports = card.parentID == nil && card.status != .done
    let evidence = reports ? try Self.evidence(args) : []
    let solved = try await solved(card, args)
    let shots = try CueShot.checked(try await shots(args.raw["show"]))
    if !reports, !shots.isEmpty { throw Failure("show 只跟着做完顶层任务：子任务与已完成的不写结果，没写") }
    let (report, sleeping) = try await store.finishTask(card.id, evidence: evidence, shots: shots, solved: solved, answeredRequests: nil)
    let ended = sleeping.isEmpty ? "" : "，\(sleeping.count) 个会话随它休眠（在干活的干完这一轮）"
    if card.status == .done {
      let noted = solved == nil ? "" : "，补记了是在哪条会话里做成的"
      return .ok("\(try await quoted(card))（\(card.id.shortID)）早已完成\(noted)" + (sleeping.isEmpty ? "，没有要休眠的会话（还在用的、已结束的不动）。" : "\(ended)。"))
    }
    return .ok(
      "\(try await quoted(card))（\(card.id.shortID)）完成了" + ended
        + (report.map { "；结果已告诉用户（\($0.id.shortID)）" + (shots.isEmpty ? "，没挂图。" : "，挂着你点名的 \(shots.count) 张。") } ?? "。")
        + (reports ? try await waiting(beside: card) : "")
        + (report.map { "\n" + CueToolReceipt(.reply, $0.id).mark } ?? ""))
  }

  /// 自己没有会话的一件，是在哪条会话里做成的：他点这件任务，就停在那条会话里 `quote` 那句后面。做完时一定要说清，不然他点开不知道是在哪做的。
  private func solved(_ card: Card, _ args: Args) async throws -> CueSolved? {
    guard card.parentID == nil, try await store.talk(of: card.id) == nil || card.status == .done && args.string("quote") != nil else { return nil }
    guard let ref = args.string("session") else {
      guard card.status != .done else { return nil }
      throw Failure(
        "\(try await quoted(card))自己没有会话，要写清是在哪做成的，什么都没写：在别的会话里顺手做成的，session 写那条会话、quote 从它说到做成了的那段回答里原样摘一句；不是在会话里做成的，session 写 \(Self.cleared)")
    }
    guard ref != Self.cleared else { return nil }
    let session = try await references.session(ref), quote = Self.bare(try args.required("quote")), messages = try await store.chatMessages(of: session.sessionID)
    // 安静了几天的对话不在库里（`SessionTranscript`），对不了那一句：只记是哪条会话
    guard !messages.isEmpty else { return CueSolved(session: session.sessionID, passage: nil) }
    guard let passage = messages.last(where: { message in
      message.role == .known(.pi) && ([message.text] + (message.tools?.items ?? []).filter { $0.kind == .said }.map(\.target)).contains { Self.bare($0).contains(quote) }
    }) else {
      throw Failure("会话「\(session.title)」的回答里没有 quote 这句，什么都没写：从 peek 或 recall 看到的那段回答里原样摘一句，一字不改")
    }
    return CueSolved(session: session.sessionID, passage: passage.id)
  }

  private func waiting(beside card: Card) async throws -> String {
    let todo = try await store.cueBoard().unstarted.filter { $0.task.projectID == card.projectID }
    guard !todo.isEmpty else { return "" }
    return "\n同项目里还没开工的：\(Self.named(todo))；要接着做的是其中一件就 start 它，不另建。"
  }

  static func named(_ items: [CueBoardItem]) -> String {
    items.prefix(waitingLimit).map { "「\($0.name.title)」（\($0.task.id.shortID)）" }.joined(separator: "、") + (items.count > waitingLimit ? " 等 \(items.count) 件" : "")
  }

  static let waitingLimit = 5

  private static func evidence(_ args: Args) throws -> [String] {
    let items = (args.strings("evidence") ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    guard (1...evidenceCount).contains(items.count) else { throw Failure("evidence 写 1–\(evidenceCount) 条证据（字符串数组），每条一句结论") }
    if let long = items.first(where: { CueName.width($0) > evidenceLimit }) {
      throw Failure("证据「\(long)」宽 \(CueName.width(long))，每条上限 \(evidenceLimit)（约 20 个汉字），没写：只写结论，如\"\(evidenceExample)\"，过程不写")
    }
    return items
  }
}
