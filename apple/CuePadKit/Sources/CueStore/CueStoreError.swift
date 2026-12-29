import Foundation

public enum CueStoreError: Error, Equatable {
  case notFound
  case changedSinceUndo
  case blankTaskContent
  case blankProjectName
  case fileTooLarge(limit: Int)
  case invalidProject
  case defaultProjectUndeletable
  case notAConflictCopy
  case attachmentHashMismatch
  case invalidAttachmentHash
  case deliveryAlreadyHanded
  case blankDeliveryContent
  case attachmentFilesNotRemoved([String])
  case strayFilesNotRemoved(removed: Int, failed: [String])
  case unsupportedSchemaVersion(Int)
  case schemaTooOld(Int)
  case invalidParent
  case blankFolderName
  case onlyIdeasInFolders
  case taskTooDeep
  case notALeaf
  case notATask
  case readOnlyLibrary
  case noMac
  case sessionEnding
  case noSession(String)
  case alreadyStarted(String)
  case sending(String)
  case stepsRemaining(Int)
  case stepInHand(String)
  case launching(String)
  case agentUnavailable(MacAgentProblem)
  case noAgent(MacAgents)
  case invalidModel(String)
  case cannotStop(String)
  case sessionInUse(String)
  case sessionTaken(String)
  case macOffline(String, String)
  case sessionUnconfirmed(String)
  case notStopped(String)
  case cannotWait(String, CannotWait)
  case unknownModel(agent: String, model: String, choices: [String])
  case cannotChangeModel(String)
  case invalidAnswer([String])
  case memoryLineTooLong(Int)
  case cueNotEnabled
  case questionIsHis(String)
  case helperTier(String)
  case questionChanged(String, now: Question?)
  case phrase(field: String, hint: String, limit: Int)
  case shots(limit: Int)
  case shotMissing(String)
}

extension CueStoreError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .notFound: String(localized: "找不到这条记录，可能已被删除")
    case .changedSinceUndo: String(localized: "已改过，无法撤销")
    case .blankTaskContent: String(localized: "任务内容不能为空")
    case .blankProjectName: String(localized: "项目名不能为空")
    case .fileTooLarge(let limit): String(localized: "文件超过 \(limit / 1_000_000) MB，无法添加")
    case .invalidProject: String(localized: "目标项目已不存在或在回收站")
    case .defaultProjectUndeletable: String(localized: "默认项目不能删除")
    case .notAConflictCopy: String(localized: "这条不是冲突的版本")
    case .attachmentHashMismatch: String(localized: "附件已损坏")
    case .invalidAttachmentHash: String(localized: "附件标识无效")
    case .deliveryAlreadyHanded: String(localized: "消息可能已经送达，无法撤回")
    case .blankDeliveryContent: String(localized: "发送内容不能为空")
    case .attachmentFilesNotRemoved(let keys): String(localized: "已永久删除，但有 \(keys.count) 个附件文件删除失败")
    case .strayFilesNotRemoved(let removed, let failed): "启动清理删掉了 \(removed) 个附件文件，\(failed.count) 处没能删：\(failed.joined(separator: "；"))"
    case .unsupportedSchemaVersion(let version): String(localized: "资料库由更新版本的 CuePad 创建（版本 \(version)），当前版本无法打开")
    case .schemaTooOld(let version): String(localized: "资料库由更早版本的 CuePad 创建（版本 \(version)），当前版本无法升级")
    case .invalidParent: String(localized: "只能挂到任务下，不能挂到自己或自己的下级下")
    case .blankFolderName: String(localized: "文件夹名不能为空")
    case .onlyIdeasInFolders: String(localized: "文件夹里只能放灵感")
    case .taskTooDeep: String(localized: "任务最多 \(Card.maxTaskDepth) 级（任务 → 子任务）")
    case .notALeaf: String(localized: "有子任务的任务不能直接关联会话，请关联它的子任务")
    case .notATask: String(localized: "灵感没有状态。请新建任务，或把它合并到任务里")
    case .readOnlyLibrary: String(localized: "资料库是只读的，写不进去")
    case .noSession(let title): "「\(title)」还没有会话"
    case .alreadyStarted(let title): "「\(title)」已有会话"
    case .stepsRemaining(let count): "还有 \(count) 个子任务没完成"
    case .stepInHand(let title): "「\(title)」的会话还没停下，同一件任务一次只开一条：没开工"
    case .sending(let title): "「\(title)」上一句的送达尚未确认：先查看会话，可能已经执行，避免重复操作"
    case .launching(let title): "「\(title)」的会话启动结果尚未确认：先查看已有会话，避免重复创建"
    case .noMac: String(localized: "没有可用的 Mac，无法新建会话。请先在 Mac 上打开 CuePad")
    case .agentUnavailable(let problem): "开不了会话：\(problem.kind.name) \(problem.reason)"
    case .noAgent(let agents): "开会话的那台 Mac 上没有能用的 Agent（\(agents.whyNone)）"
    case .invalidModel(let agent): "\(agent) 的 model 写成 provider/id：提供方与模型 id 用 / 隔开（Claude Code、Codex 只写 id）"
    case .unknownModel(let agent, let model, _): "\(agent) 没有 \(model)"
    case .cannotChangeModel(let title): "会话「\(title)」换不了模型（它的记录还没到）"
    case .cannotStop(let title): "会话「\(title)」现在停不了：没在跑一轮，或在等回答"
    case .macOffline(let title, let mac):
      "会话「\(title)」所在的「\(mac)」此刻不在线（睡着、关机或 CuePad 没开）：这次没有发出，那台开机前对它做什么都送不到"
    case .sessionUnconfirmed(let title):
      "会话「\(title)」此刻在做什么还没确认（它所在的 Mac 这次开机后还没报过它，或报的状态这个版本不认识）：这次没有发出"
    case .sessionEnding: String(localized: "会话正在休眠，完成后才能关联或发送")
    case .sessionInUse(let title): "会话「\(title)」还在用（没做完的事绑着它、下一步要接着用它、它在干活，或有话正送进去），没结束"
    case .sessionTaken(let task): String(localized: "这个会话正在做「\(task)」：先把它做完，或给这件事开个新会话")
    case .notStopped(let title): "会话「\(title)」没停着（在跑或已结束）"
    case .cannotWait(let title, let why):
      switch why {
      case .notResting: "会话「\(title)」没歇着（在提问、出错、被打断或已结束），等不了别的会话"
      case .helping: "会话「\(title)」是别的会话叫来帮忙的，停下就是交回：没让它等"
      case .over: "会话「\(title)」要等的那条已经结束，不会再停下：没让它等"
      case .circular: "会话「\(title)」要等的那条自己在等它，两头都不会动：没让它等"
      }
    case .invalidAnswer(let options): "会话在等提问的回答，答案要是其中之一（原文或从 1 起的序号）：\(options.joined(separator: " / "))"
    case .memoryLineTooLong(let limit): String(localized: "太长了，最多 \(limit) 字")
    case .cueNotEnabled: "Cue 没有启用"
    case .questionIsHis(let title): "会话「\(title)」在问他，这一问由他自己回（没交给你全权，或是他刚聊的那一轮）：没答"
    case .helperTier(let title): "会话「\(title)」是别的会话叫来帮忙的，不单独换档：它问的、出的错由他自己管"
    case .questionChanged(let title, let now): now == nil ? String(localized: "会话「\(title)」的问题已失效，未提交回答") : String(localized: "会话「\(title)」已换问题，未提交回答")
    case .phrase(let field, let hint, let limit): "\(field)：\(hint)，一行、不超过 \(limit) 字"
    case .shots(let limit): "点名的图至多 \(limit) 张、不能重复"
    case .shotMissing(let id): "发到手机的里没有 \(id)"
    }
  }
}
