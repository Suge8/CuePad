import CueStore

extension CueStoreError {
  static let choicesListed = 20

  var cueAdvice: String? {
    switch self {
    case .noSession: "先 \(TaskAction.start.rawValue) 开工，它的正文会作为第一句"
    case .alreadyStarted: "用 \(TaskAction.say.rawValue) 对它说话"
    case .stepsRemaining: "先把它们做完并 \(TaskAction.done.rawValue)（不用做的，evidence 写明为什么不用做）"
    case .stepInHand: "等它停下、核过再开；他要这一步同时做，就 \(TaskAction.add.rawValue) 带 from 写它的 id，把它拿出来单独成一件；他要换掉它就先 \(TaskAction.stop.rawValue) 再开；定时到点的，这一次跳过"
    case .agentUnavailable: "\(TaskAction.start.rawValue) 的 agent 换成系统提示里列着的那几家"
    case .noAgent: "用 tell 告诉用户"
    case .unknownModel(_, _, let choices):
      choices.count <= Self.choicesListed ? "能选的是 \(choices.joined(separator: "、"))，照抄其一" : "用 setup look agents 看能选的，照抄其一"
    case .cannotChangeModel: "用 \(TaskAction.start.rawValue) 带 fresh:true 和 model 开新会话"
    case .macOffline: "别重试，等它开机；急的用 tell 告诉他"
    case .sessionUnconfirmed: "等它报了再说；要看它最后在做什么用 task \(TaskAction.peek.rawValue)"
    case .sessionInUse: "那件事做完时 \(TaskAction.done.rawValue) 那件事；那件已了结的，它停下就随之休眠，不用收"
    case .sessionTaken: "同一件事接着做用 \(TaskAction.say.rawValue) 或给它 \(TaskAction.edit.rawValue) 加子任务；别的事用 \(TaskAction.start.rawValue) 开新会话"
    case .notStopped: "留给他回只用在它空闲、在等回答、出错或被打断时"
    case .cannotWait(_, .notResting): "在提问的先 \(TaskAction.say.rawValue) 作答，出错的先让它继续"
    case .cannotWait(_, .over): "\(TaskAction.peek.rawValue) 那条看结果，直接 \(TaskAction.say.rawValue) 给它"
    case .cannotWait(_, .circular): "\(TaskAction.say.rawValue) 让其中一条先接着做"
    case .questionChanged(_, let now?):
      "现在的这一问是 \(CueEnvelope.asked(now, 200))"
        + CueEnvelope.options(now)
        + "。这一问你还没看过，不要照原来的答案答：重新判断，要答就带 question 写它的标识再 \(TaskAction.say.rawValue)；拿不准就 \(TaskAction.leave.rawValue) 留给他"
    case .questionChanged(_, nil): "用 \(TaskAction.peek.rawValue) 看它现在在做什么"
    case .questionIsHis: "不用管，他看得到；他明说要你答，先 \(TaskAction.tier.rawValue) 换成 full 再答"
    case .cueNotEnabled: "不能派活：等用户在 CuePad 里重新启用"
    case .shots: "show 只挑回答问题必须看的、证明结论的最终成果"
    case .shotMissing: "照 task \(TaskAction.peek.rawValue) 里列的 id 写"
    default: nil
    }
  }
}
