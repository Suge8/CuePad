import Foundation

public struct DeliveryPreparation: Sendable {
  public let reason: ShownText
  public let wait: @Sendable () async throws -> Void

  public init(reason: ShownText, wait: @escaping @Sendable () async throws -> Void) {
    self.reason = reason
    self.wait = wait
  }

  public static let upgrading = ShownText("会话组件正在更新")
  public static let attachmentExpired = ShownText("附件未及时传到这台 Mac，未发出，可以重发")
  public static let attachmentMissing = ShownText("附件下载后仍不在这台 Mac 上，未发出，可以重发")
  public static let abandoned = ShownText("请求已取消，没有发送")
  public static let ready = ShownText("准备完成，等待发送")
}

public enum DeliveryAdmission: Sendable {
  public enum Access: Sendable { case resumable, existingOnly }

  case ready(Access)
  case waiting(DeliveryPreparation)
}
