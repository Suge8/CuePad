import CloudKit
import CueStore

public enum SyncPullResult: Equatable, Sendable {
  case newData
  case noData
  /// 落了一页积压、后面还有（新设备或令牌作废后的全区扫描，`ZonePuller` 一次拉取只走一页）：拉到了东西，只是还没和 iCloud 对上。
  case catchingUp
  /// 没拉成：同步停着、被按住、账号还没认好。
  case incomplete

  /// 这次拉完本机和 iCloud 对上了：云端那时有的，本机都有了。
  public var caughtUp: Bool { self == .newData || self == .noData }
}

public enum SyncStatus: Equatable, Sendable {
  case starting
  case idle
  case offline
  case noAccount
  case accountRestricted
  /// iCloud 确定答了账号暂时不可用（`CKAccountStatus.temporarilyUnavailable`、`CKError.accountTemporarilyUnavailable`）：
  /// 登着、但还不能用 CloudKit，等它报账号变了
  case accountUnavailable
  /// 账号还没认成：认的时候出错、超时（没网时必然），或认到一半
  case accountUnconfirmed
  case quotaExceeded
  case needsDecision(SyncDecision)
  case outdated
  case failed
  case unavailable(String)
}

public enum SyncDecision: Equatable, Sendable {
  case accountSwitched
  case cloudDataDeleted
  case cloudDataReset
}

public enum SyncResolution: Sendable {
  case uploadLocal
  case eraseLocal
}

public struct SyncIssue: Equatable, Sendable {
  public enum Kind: Sendable {
    case upload
    case request
    case incoming
  }

  public enum Problem: Equatable, Sendable {
    case refused
    case local
    case fileMissing
    case unknownType
    case damaged

    init(_ error: any Error) { self = error is CKError ? .refused : .local }
  }

  public var kind: Kind
  public var recordType: String?
  public var recordName: String?
  public var problem: Problem
  public var detail: String?

  public init(kind: Kind = .incoming, recordType: String? = nil, recordName: String? = nil, problem: Problem, detail: String? = nil) {
    self.kind = kind
    self.recordType = recordType
    self.recordName = recordName
    self.problem = problem
    self.detail = detail
  }

  func sameAs(_ other: SyncIssue) -> Bool { kind == other.kind && recordName == other.recordName }

  /// 收到的内容里，没能落库的算（之后每次拉取重取，落进去了才消掉）；认不出、跳过的不算。
  var isFailure: Bool { kind != .incoming || problem == .local }
}

extension Error {
  /// CloudKit 的 `localizedDescription` 常只剩"错误 14"，原话在 userInfo 的说明项里；一批里逐条的失败取第一条，底层错误接在后面。
  /// 整个 `description` 带记录内容，不进日志；也不带请求编号之类的排查噪音。
  public var brief: String {
    let error = self as NSError
    let source: String? =
      switch error.domain {
      case CKErrorDomain: "CloudKit"
      case NSURLErrorDomain: "网络"
      default: nil
      }
    guard let source else { return self is LocalizedError || Swift.type(of: self) is NSError.Type ? localizedDescription : "\(self)" }
    if let items = error.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: any Error], let first = items.values.first {
      return "\(source) \(error.code)：\(items.count) 条失败，如 \(first.brief)"
    }
    let said = ["CKErrorDescription", "ServerErrorDescription", NSLocalizedDescriptionKey].lazy.compactMap { error.userInfo[$0] as? String }.first
    let under = (error.userInfo[NSUnderlyingErrorKey] as? any Error).map { "（\($0.brief)）" } ?? ""
    let name = error.domain == CKErrorDomain ? CKError.Code(rawValue: error.code)?.name.map { " \($0)" } ?? "" : ""
    return "\(source) \(error.code)\(name)" + (said.map { "：\($0)" } ?? "") + under
  }

  var diagnosis: String { "\(localizedDescription)（\(self)）" }
}

public enum AlertSubscriptionStatus: Equatable, Sendable {
  case off
  case active
  case offline
  case failed(String)
}

public struct SyncState: Equatable, Sendable {
  public var status: SyncStatus
  /// 连着、没事要说（`status == .idle`）而这一刻有东西在发或在收。
  public var busy: Bool
  public var issues: [SyncIssue]
  public var alerts: AlertSubscriptionStatus
  /// 在追积压：这台没见过的内容正一页页地到（回到前台拉到的积压、新设备或令牌作废后的全区扫描）。对话先不跟到最新、不算看过、头像不反应。
  /// 升级后补列（`ZonePuller.fillPage`）不算：新变更照常到，它只是后台补旧记录里没拉到的列。
  public var catchingUp: Bool
  /// 全区扫描走了几成（0..<1，`SyncCoordinator.show`）：落了的条数比开始时本机已有的条数，每落一页涨一截，打断后再来接着上次的数。
  /// 只在扫描不止一页、且本机原来有内容时有：新设备第一遍不知道云端一共多少条，平常一页页拉新变更的也没有。有它时算在忙（`busy`）。
  public var catchUpProgress: Double?
  public var reconciled: Bool
  public var filesOverQuota: Bool

  public init(
    status: SyncStatus, busy: Bool = false, issues: [SyncIssue], alerts: AlertSubscriptionStatus = .off, catchingUp: Bool = false,
    catchUpProgress: Double? = nil, reconciled: Bool = false, filesOverQuota: Bool = false
  ) {
    self.status = status
    self.busy = busy
    self.issues = issues
    self.alerts = alerts
    self.catchingUp = catchingUp
    self.catchUpProgress = catchUpProgress
    self.reconciled = reconciled
    self.filesOverQuota = filesOverQuota
  }
}

struct SendOutcome: Sendable {
  var progressed: Bool
  var fault: SyncFault?
  var paused = false
  /// 回复属于换区之前发出的上传，没记账（`SyncCoordinator.sent`）。
  var outdated = false
}

extension CKError.Code {
  fileprivate var name: String? {
    switch self {
    case .networkFailure: "networkFailure"
    case .networkUnavailable: "networkUnavailable"
    case .serviceUnavailable: "serviceUnavailable"
    case .serverResponseLost: "serverResponseLost"
    case .requestRateLimited: "requestRateLimited"
    case .zoneBusy: "zoneBusy"
    case .operationCancelled: "operationCancelled"
    case .batchRequestFailed: "batchRequestFailed"
    case .partialFailure: "partialFailure"
    case .notAuthenticated: "notAuthenticated"
    case .managedAccountRestricted: "managedAccountRestricted"
    case .accountTemporarilyUnavailable: "accountTemporarilyUnavailable"
    case .quotaExceeded: "quotaExceeded"
    case .serverRecordChanged: "serverRecordChanged"
    case .zoneNotFound: "zoneNotFound"
    case .userDeletedZone: "userDeletedZone"
    case .changeTokenExpired: "changeTokenExpired"
    case .limitExceeded: "limitExceeded"
    case .unknownItem: "unknownItem"
    case .serverRejectedRequest: "serverRejectedRequest"
    case .internalError: "internalError"
    default: nil
    }
  }
}
