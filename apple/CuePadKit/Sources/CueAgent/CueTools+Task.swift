import CueStore
import CueText
import Foundation

extension CueTools {
  func task(_ args: Args) async throws -> Result {
    let rawAction = try args.required("action")
    guard let action = TaskAction(rawValue: rawAction) else {
      throw Failure("task 没有 \(rawAction)：可用 \(TaskAction.allCases.map(\.rawValue).joined(separator: " / "))")
    }
    let allowed: Set<String>?
    switch action {
    case .bind: allowed = ["action", "task", "session"]
    case .unbind: allowed = ["action", "task"]
    default: allowed = nil
    }
    if action == .start, args.string("session") != nil {
      throw Failure("start 不支持 session：关联已有会话用 bind")
    }
    if let allowed, let unsupported = args.raw.keys.filter({ !allowed.contains($0) }).sorted().first {
      throw Failure("\(action.rawValue) 不支持参数 \(unsupported)：关联已有会话用 bind，开工用 start")
    }
    switch action {
    case .add: return try await add(args)
    case .edit: return try await edit(args)
    case .start: return try await start(args)
    case .bind:
      let card = try await references.task(args.required("task"))
      let ref = try args.required("session")
      guard case .session(let session) = try await references.sessionRef(ref) else { throw Failure("bind 的 session 要写会话 id 或会话名") }
      try await store.bindSession(session.sessionID, to: card.id)
      return .ok("已把\(try await quoted(card))关联到会话「\(session.title)」。（\(card.id.shortID)）")
    case .unbind:
      let card = try await references.task(args.required("task"))
      try await store.unbindSession(from: card.id)
      return .ok("已解除\(try await quoted(card))的会话关联。（\(card.id.shortID)）")
    case .say: return try await say(args)
    case .peek:
      switch try await references.place(args) {
      case .session(let session)?: return try await peek(session)
      case .task(let card)?: return try await peek(card)
      case nil: return try await board()
      }
    case .stop:
      let target = try await speaker(args)
      return try await stopped(try await store.stopSession(target.session, host: try await host(), cue: true), target)
    case .wait:
      _ = try await host()
      let target = try await speaker(args), other = try await references.session(args.required("on"))
      let (awaited, asked) = try await store.wait(target.session, on: other.sessionID)
      let reply = awaited.lastReply.map { " · 最近回复：\(CueEnvelope.clip($0, Self.latestSaidLimit))" } ?? ""
      return .ok(
        "\(target.label)先等着：不用对它说一声，它等的这条再停下时带着结果叫醒你；交回里还有要他定的，再 \(TaskAction.leave.rawValue)。（\(target.short)）\n"
          + "等的是（\(awaited.shortID)）\(Self.sessionHead(awaited, now: store.timing.now(), duty: try await store.cueAssignment()))\(reply)"
          + asked.map { "\n它问过你的，算有着落了：\(CueEnvelope.clip($0, Self.latestSaidLimit))" }.joined())
    case .leave:
      _ = try await host()
      let target = try await speaker(args)
      try await store.leaveToYou(target.session)
      return .ok("已把\(target.label)留给他回：进了等你、推到他手机，他或你再对它说话就作废。（\(target.short)）")
    case .take:
      _ = try await host()
      let target = try await speaker(args)
      guard try await store.takeBack(target.session) else { throw Failure("\(target.label)没留给他回（或已作废），不用收回") }
      return .ok("已收回\(target.label)：不再是新回复、出了等你。（\(target.short)）")
    case .done: return try await done(args)
    case .tier:
      let target = try await speaker(args)
      guard let tier = args.string("tier").flatMap(CueTier.init(rawValue:)) else { throw Failure("tier 写 \(CueTier.allCases.map(\.rawValue).joined(separator: " / "))") }
      try await store.setTier(tier, of: target.session, cue: true)
      return .ok("已把\(target.label)换成「\(CueEnvelope.tierNote(tier))」。（\(target.short)）")
    }
  }

  private func done(_ args: Args) async throws -> Result {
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
    let shots = try CueShot.checked(try await shots(args.raw["show"]))
    if !reports, !shots.isEmpty { throw Failure("show 只跟着做完顶层任务：子任务与已完成的不写结果，没写") }
    let (report, sleeping) = try await store.finishTask(card.id, evidence: evidence, shots: shots, answeredRequests: nil)
    let ended = sleeping.isEmpty ? "" : "，\(sleeping.count) 个会话随它休眠（在干活的干完这一轮）"
    if card.status == .done {
      return .ok("\(try await quoted(card))（\(card.id.shortID)）早已完成" + (sleeping.isEmpty ? "，没有要休眠的会话（还在用的、已结束的不动）。" : "\(ended)。"))
    }
    return .ok(
      "\(try await quoted(card))（\(card.id.shortID)）完成了" + ended
        + (report.map { "；结果已告诉用户（\($0.id.shortID)）" + (shots.isEmpty ? "，没挂图。" : "，挂着你点名的 \(shots.count) 张。") } ?? "。")
        + (reports ? try await waiting(beside: card) : "")
        + (report.map { "\n" + CueToolReceipt(.reply, $0.id).mark } ?? ""))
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

  private static func name(_ raw: String, _ what: String) throws -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw Failure("\(what)不能为空") }
    let width = CueName.width(name)
    guard width <= CueName.limit else {
      throw Failure("\(what)「\(name)」宽 \(width)，上限 \(CueName.limit)（约 12 个汉字），什么都没写：只留要做成的结果，细节写进 body")
    }
    return name
  }

  private func add(_ args: Args) async throws -> Result {
    let heading = try Self.name(try args.required("title"), "标题")
    let names = try (args.strings("steps") ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { try Self.name($0, "子任务") }
    let session = try await args.string("session").asyncMap(references.session)
    let step = try await args.string("from").asyncMap(references.task)
    if session != nil, step != nil { throw Failure("from 拿的是还没开工的一步，不带 session") }
    if session != nil, args.string("body") != nil { throw Failure("带 session 时不写 body：会话已经在做，话用 say 对它说") }
    let launch = args.bool("start") == true ? try await Launch(args, tools: self) : nil
    if session != nil, launch != nil { throw Failure("带 session 时不写 start：会话已经在做，话用 say 对它说") }
    if let session, let busy = try await store.taskHolding(session.sessionID) {
      throw Failure("会话「\(session.title)」正在做\(try await quoted(busy))（\(busy.id.shortID)）：同一件事接着做用 say 或给它 edit 加子任务")
    }
    let projectID = if let step, args.string("project") == nil { step.projectID } else { try await references.addProject(args, session: session) }
    let rest = session == nil
      ? Self.body(said: try Self.excerpt(args.strings("said"), of: try await store.cueSaidInHand()), added: args.string("body"), by: try await store.cueProfile()?.name)
      : nil
    if session == nil, step == nil, let same = try await references.openTask(titled: heading, in: projectID) {
      guard same.parentID == nil else {
        let own = same.status == .todo ? "就是它、要单独拿出来做，再 add 带 from:\(same.id.shortID)" : "它已经在做，同一件事对它 say"
        throw Failure("已有同名的一步\(try await quoted(same))（\(same.id.shortID)），没建：\(own)；是另一件，换个分得清的标题")
      }
      let dropped = rest != nil || !names.isEmpty ? "，这次摘的话、正文与子任务都没写进去（用 edit 的 append、steps 补上）" : ""
      let unstarted = launch == nil ? "" : "，也没开工（它没开工就 start）"
      return .ok("已有没做完的\(try await quoted(same))（\(same.id.shortID)），没再建\(dropped)\(unstarted)：同一件事接着用它。")
    }
    let top: Card, made: String
    if let step {
      top = try await takeOut(step, to: projectID, titled: heading, adding: rest, steps: names)
      made = "拿出来单独成一件（原来那件的标题还包着它，就用 edit 改准）："
    } else {
      top = try await store.createTask(CueLines.joined(title: heading, rest: rest), steps: names, session: session?.sessionID, in: projectID)
      try await store.noteRead(top, by: CueStore.cueReader)
      made = "建好了"
    }
    var text = made + "\(try await quoted(top))（\(top.id.shortID)）" + (names.isEmpty ? "" : "，\(names.count) 个子任务")
    if let session {
      let leaf = try await store.workingLeaf(of: top.id)
      text += "，" + (leaf.id == top.id ? "" : try await quoted(leaf)) + "绑上了会话「\(session.title)」"
    }
    text += "，在项目「\(try await store.project(projectID)?.name ?? "")」里。"
    guard let launch else { return .ok(text) }
    do {
      let started = try await self.start(try await store.workingLeaf(of: top.id), launch)
      return Result(text: text + started.text, isError: started.isError)
    } catch {
      return Result(text: text + "没开工：\(Self.message(error))（建好的任务照留，修好后 start）", isError: true)
    }
  }

  /// 还没开工的一步拿出来单独成一件：一件任务的子任务一次只做一步，要同时做的各是一件。
  private func takeOut(_ step: Card, to project: UUID, titled heading: String, adding rest: String?, steps: [String]) async throws -> Card {
    guard step.parentID != nil else { throw Failure("\(try await quoted(step))本来就单独是一件：直接 start") }
    guard step.status == .todo, try await store.sessionsBound(to: step.id).isEmpty else {
      throw Failure("\(try await quoted(step))已经有会话在做或做过，没拿出来：接着做就对它 say")
    }
    try await store.moveCard(step.id, to: .top(project: project), after: nil)
    try await store.updateCard(step.id) { card in
      card.body = CueLines.renamed(card.body, to: heading)
      if let rest { card.rest = [card.rest, rest].compactMap(\.self).joined(separator: "\n\n") }
    }
    for name in steps { _ = try await store.createTask(name, under: step.id) }
    return try await store.card(step.id) ?? step
  }

  /// said 是 Cue 从他这一轮的原话里摘出的、说这件活的几段：只能摘不能改，每段要原样在原话里（空白不计）。
  /// 他这一轮说了话就一定要摘：整轮贴进去会把说给 Cue 的话（交给谁、快点、做完告诉我）也交给干活的会话。
  static func excerpt(_ picked: [String]?, of said: [String]) throws -> [String] {
    guard picked != [cleared] else { return [] }
    let parts = (picked ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    guard !parts.isEmpty || said.isEmpty else {
      throw Failure("要带 said，什么都没建：从他这一轮的原话里摘出说这件活的几段；一段都没有就写 [\"\(cleared)\"]")
    }
    let whole = bare(said.joined())
    if let stray = parts.first(where: { !whole.contains(bare($0)) }) {
      throw Failure("said 的「\(stray)」不在他这一轮的原话里，什么都没建：只摘抄原话，一字不改；你自己的话写进 body")
    }
    return parts
  }

  static func body(said: [String], added: String?, by name: String?) -> String? {
    let added = added?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !said.isEmpty else { return added.isEmpty ? nil : added }
    let words = said.joined(separator: "\n\n")
    guard !added.isEmpty else { return words }
    return words + "\n\n" + "\(name ?? CueProfile.defaultName):\n" + added
  }

  private func edit(_ args: Args) async throws -> Result {
    let card = try await references.task(args.required("task"))
    let heading = try args.string("title").map { try Self.name($0, "标题") }
    let steps = try args.strings("steps").map { try $0.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { try Self.name($0, "子任务") } }
    if args.string("body") != nil, args.string("append") != nil { throw Failure("body 换掉整段正文、append 接在后面：只写一个") }
    if steps != nil, card.parentID != nil { throw Failure("子任务只能加在顶层任务上：task 写它的顶层任务") }
    let reopen = args.bool("reopen") == true
    if reopen, card.status != .done { throw Failure("\(try await quoted(card))没完成，不用改回") }
    var done: [String] = []
    if reopen {
      try await store.setStatus(card.id, .todo)
      done.append("改回了没做完")
    }
    if let heading {
      try await store.updateCard(card.id, by: CueStore.cueReader) { $0.body = CueLines.renamed($0.body, to: heading) }
      done.append("改了标题")
    }
    if let body = args.string("body") {
      let cleared = body.trimmingCharacters(in: .whitespacesAndNewlines) == Self.cleared
      if let card = try await store.card(card.id), card.rest == nil { try await store.noteRead(card, by: CueStore.cueReader) }
      if let current = try await store.replaceCard(card.id, by: CueStore.cueReader, { $0.rest = cleared ? nil : body }) {
        done.append("正文没换：你读过之后有人改过它，或你没读过原文。现在的正文是下面这段，在它上面改好，再 edit 一次 body：\n\(current.rest ?? "")")
        return Result(text: "\(try await quoted(current))" + done.joined(separator: "；"), isError: true)
      }
      done.append(cleared ? "清掉了正文" : "换了正文")
    } else if let more = args.string("append")?.trimmingCharacters(in: .whitespacesAndNewlines), !more.isEmpty {
      try await store.updateCard(card.id, by: CueStore.cueReader) { card in card.rest = [card.rest, more].compactMap(\.self).joined(separator: "\n\n") }
      done.append("正文后面接上了这段")
    }
    if heading != nil || args.string("body") != nil || args.string("append") != nil, try await !store.sessionsBound(to: card.id).isEmpty {
      done.append("会话正做着的，CuePad 会提醒它去读，不用再 \(TaskAction.say.rawValue)；停着的不会被叫醒，要它接着做就 \(TaskAction.say.rawValue)")
    }
    if let steps {
      let existing = Set(try await store.children(of: card.id).filter(\.isTask).map { $0.heading })
      var added = 0
      for step in steps where !existing.contains(step) {
        _ = try await store.createTask(step, under: card.id)
        added += 1
      }
      done.append("追加了 \(added) 个子任务")
    }
    if let ref = args.string("project") {
      let project = try await references.project(ref)
      let top = try await store.topTask(of: card.id)
      try await store.moveCard(top, to: .top(project: project.id), after: nil)
      done.append("连同子任务挪到了项目「\(project.name)」")
    }
    guard !done.isEmpty else { throw Failure("edit 至少给 title、body、append、steps、project、reopen 之一") }
    return .ok("\(try await quoted(try await store.card(card.id) ?? card))（\(card.id.shortID)）：\(done.joined(separator: "，"))。")
  }

  private struct Launch {
    var agent: AgentKind?
    var model: String?
    var thinking: ThinkingLevel?
    var fresh: Bool
    var host: String

    init(_ args: Args, tools: CueTools) async throws {
      agent = try args.string("agent").map { raw -> AgentKind in
        guard let agent = AgentKind(rawValue: raw) else { throw Failure("agent 只能是 \(CueTools.agents)") }
        return agent
      }
      model = args.string("model")
      thinking = try CueTools.effort(args)
      fresh = args.bool("fresh") == true
      host = try await tools.host()
    }
  }

  private func start(_ args: Args) async throws -> Result {
    let leaf = try await references.workingLeaf(try args.required("task"))
    return try await start(leaf, try await Launch(args, tools: self))
  }

  private func start(_ leaf: Card, _ launch: Launch) async throws -> Result {
    let host = launch.host
    let request = try await store.startLeaf(
      leaf.id, agent: launch.agent, fresh: launch.fresh, model: launch.model, thinking: launch.thinking, host: host, cue: true)
    if request.mode == .known(.start) { return Self.result(of: request, "已请 Mac 为\(try await quoted(leaf))开新会话，正文作为第一句。", leaf.id.shortID) }
    let switched = Self.switched(launch.model, launch.thinking)
    return try await spoken(request, "\(switched)请求\(try await quoted(leaf))沿用上一步的会话，正文作为下一句", tail: leaf.id.shortID, from: host)
  }

  static func effort(_ args: Args) throws -> ThinkingLevel? {
    try args.string("effort").map { raw -> ThinkingLevel in
      guard let level = ThinkingLevel(rawValue: raw) else { throw Failure("effort 只能是 \(ThinkingLevel.allCases.map(\.rawValue).joined(separator: " / "))") }
      return level
    }
  }
}
