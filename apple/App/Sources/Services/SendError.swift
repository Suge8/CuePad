import CueStore
import Foundation

nonisolated enum SendError: Error, Equatable {
    case attachmentUnavailable(String)
    case sessionNotOnThisMac(String)
    case unsupportedTarget(String)
    case unsupportedMode(String)
    case notDelivered(String)
    case unconfirmed(String)
    case sessionFileMissing
    case stepGone
    case noCodeDirectory(String)
    case projectNotHere
    case directoryMissing(String)
    case alreadyHanded
    case withdrawalPending
    case alreadyHeard
    case macOff(String)
    case remoteOff(String)
    case noReply
}

extension SendError: ShownError {
    var shown: String.LocalizationValue {
        switch self {
        case .attachmentUnavailable: "正文里有附件已丢失，无法发送"
        case .sessionNotOnThisMac(let name): "Agent 会话「\(name)」已经结束，或不在这台 Mac 上"
        case .unsupportedTarget(let name): "这台 Mac 不支持发送到「\(name)」"
        case .unsupportedMode(let raw): "这台 Mac 上的 CuePad 不支持这种发送方式（\(raw)），请更新"
        case .notDelivered(let reason): "未送达：\(reason)"
        case .unconfirmed(let reason): "\(reason)"
        case .sessionFileMissing: "这台 Mac 上找不到这个会话（会话文件可能已被删除）"
        case .stepGone: "Mac 上已找不到这一步"
        case .noCodeDirectory(let project): "项目「\(project)」还没有绑定文件夹"
        case .projectNotHere: "项目还没有同步到这台 Mac，请稍后重试"
        case .directoryMissing(let folder): "目录不存在：\(folder)"
        case .alreadyHanded: "消息可能已经送达，无法撤回"
        case .withdrawalPending: "已请求撤回，等待那台 Mac 确认；还没处理的消息会撤回"
        case .alreadyHeard: "Cue 已收到，无法撤回"
        case .macOff(let mac): "「\(mac)」离线，未发出"
        case .remoteOff(let mac): "「\(mac)」已关闭手机遥控，未发出。请在那台 Mac 的设置里打开"
        case .noReply: "那台 Mac 没有回应"
        }
    }
}
