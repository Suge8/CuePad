import CueText
import Foundation

/// 一件事显示的名字，看板、会话条、会话页、Cue、灵动岛、通知、`cuepad task list` 都读这一处：
/// 顶层任务的标题；任务没起名（标题那一行是空的）时用会话的标题；还没开成会话时用那条没了结的开新会话请求里要说的那句（`pendingLaunches`）；
/// 在做（做过）的是其中一步时，那一步的标题是副标题。
public struct TaskName: Sendable, Equatable {
  public var title: String
  public var step: String?

  /// `title` 是顶层任务的标题（`CueSummary.plainTitle`），`step` 是那一步的，`launch` 是这件事还没了结的开新会话请求。
  public init(title: String?, step: String? = nil, session: String?, launch: DeliveryRequest? = nil) {
    let said = launch?.launch?.prompt.map { CueSummary.plainTitle(of: $0) }
    self.title = [title, session, said].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? ""
    self.step = step.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// `task` 是顶层任务，`step` 是会话做的那一张（叶子）：是顶层自己时没有副标题。
  public init(task: Card?, step: Card? = nil, session: String?, launch: DeliveryRequest? = nil) {
    self.init(
      title: task.map { CueSummary.plainTitle(of: $0.body) },
      step: step.flatMap { $0.id == task?.id ? nil : CueSummary.plainTitle(of: $0.body) }, session: session, launch: launch)
  }

  public init(_ task: SessionTask?, session: String) {
    self.init(title: task?.title, step: task?.step, session: session)
  }

  init(owner: (task: Card, leaf: Card)?, session: SessionState) {
    self.init(task: owner?.task, step: owner?.leaf, session: session.title)
    if let helper = session.helperName { step = helper }
  }

  /// 照一张卡取的名字（`CueStore.label(of:)`）在字里怎么写：是一步写那一步，是整件事写事的名字，都没有写"没起名的任务"。
  public var label: String { step ?? (title.isEmpty ? "没起名的任务" : title) }
}

extension TaskName {
  /// 显示一条会话时：这件事与这条会话都还没名字，用它所在的地方（`SessionState.place`）顶上。只在显示处用，不进库。
  public func or(place: String?) -> TaskName {
    guard title.isEmpty, let place else { return self }
    var shown = self
    shown.title = place
    return shown
  }
}

extension SessionState {
  /// 叫来帮忙的（`calledBy`）在那件事的名字后面写是哪一家，写在步骤那一格。
  var helperName: String? { calledBy == nil ? nil : agent.known?.name }

  /// 显示没名字的会话用的地方：它所在的项目，认不出项目时用目录名。
  public func place(in project: Project?) -> String? { project?.shownName ?? folder }
}

extension CueStore {
  /// 这些会话各自的名字：按它归属的那件事（`sessionOwners`），不归哪件事的是会话自己的标题。
  public func names(of sessions: [SessionState]) throws -> [String: TaskName] {
    let owners = try sessionOwners(sessions.map(\.sessionID))
    return Dictionary(sessions.map { ($0.sessionID, TaskName(owner: owners[$0.sessionID], session: $0)) }) { first, _ in first }
  }

  /// 摆给人看、交给 Agent 的会话名：它那件事的名字，没有就是会话标题、所在的地方，都没有用 id 开头几位。库里没有的会话不在里面。
  public func sessionNames(_ sessionIDs: some Collection<String>) throws -> [String: String] {
    guard !sessionIDs.isEmpty else { return [:] }
    return try sessionItems(sessionIDs: Array(Set(sessionIDs))).mapValues { item in
      let named = item.name(at: .always()).title
      return named.isEmpty ? item.state.shortID : named
    }
  }

  /// 一张任务卡（顶层或其中一步）的名字；任务没起名时用这一步的会话，没有就用这件事最近的会话的标题，再没有就用它没了结的开新会话请求。
  public func name(of task: Card) throws -> TaskName {
    let top = task.parentID == nil ? task : try find(Card.self, try top(of: task.id)) ?? task
    let session = try task.piSessionID.flatMap(sessionState) ?? latestSession(of: top.id)
    let launch = try session == nil ? pendingLaunches(of: [task.id])[task.id] : nil
    return TaskName(task: top, step: task, session: session?.title, launch: launch)
  }

  /// Cue 看到的字（工具结果、信封、出错）与交回里一张卡的名字：宿主补的空任务没有标题，名字随会话，不能直接写 `heading`。
  public func label(of task: Card) throws -> String { try name(of: task).label }
}

extension SessionState {
  /// 会话自己的标题，改名在途时按改名算：发出到送达之间显示新名字；送达后会话报上来的标题若已不是改名前那个，以它为准。
  public func title(renamedBy request: DeliveryRequest?, at moment: Speech.Moment) -> String {
    guard let request, let name = request.config?.name else { return title }
    switch Speech.trip(request, at: moment) {
    case .sending, .sent: return name
    case .delivered: return title != request.target.name ? title : name
    case .preparing, .failed, .unconfirmed: return title
    }
  }
}

extension SessionListItem {
  public func sessionTitle(at moment: Speech.Moment) -> String { state.title(renamedBy: rename, at: moment) }

  public func name(at moment: Speech.Moment) -> TaskName { TaskName(task, session: sessionTitle(at: moment)).or(place: state.place(in: project)) }
}

extension CueBoardItem {
  /// 看板上这件事的名字：副标题是正在做的那一步（几步同时在做时取第一步），做完了的事不带。
  public var name: TaskName {
    TaskName(task: task, step: task.completedAt == nil ? leaves.first?.leaf : nil, session: session?.title, launch: launch)
  }
}
