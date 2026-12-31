import CueText
import Foundation

/// 在手机、iPad 或另一台 Mac 上重新登录那台 Mac 上的一家 Agent：先要登录页（`page`，那台 Mac 取回后随办成写回这条请求），登录页给了登录码的再发一条把它带回去（`code`）。
/// 不能在别处登完的，那台 Mac 就地打开登录的地方，没有 `page`。
public struct LoginRequest: StoredJSON, Equatable, Sendable {
  public var source: Fault.Source
  public var code: String?
  public var page: LoginPage?

  public init(source: Fault.Source, code: String? = nil) {
    self.source = source
    self.code = code
  }
}

public struct LoginPage: Codable, Equatable, Sendable {
  public enum Code: Codable, Equatable, Sendable {
    /// 在登录页上填这个码，登完它自己知道
    case shown(String)
    /// 登完网页给一个码，要带回去
    case returned
  }

  public var url: URL
  public var code: Code

  public init(url: URL, code: Code) {
    self.url = url
    self.code = code
  }
}

extension DeliveryRequest {
  public var login: LoginRequest? { mode == .known(.login) ? LoginRequest(stored: content) : nil }
}

extension CueStore {
  public func requestLogin(_ login: LoginRequest, on host: String) throws -> DeliveryRequest {
    try requestDelivery(login.stored, to: SendTarget(kind: .mac, name: Fault(.login, at: login.source).request, ref: nil), on: host, mode: .login)
  }
}
