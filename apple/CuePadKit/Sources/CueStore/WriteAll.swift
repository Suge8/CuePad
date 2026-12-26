#if os(macOS)
import Darwin
import Foundation

/// 往管道、套接字里写只经这里：对端没了只是写不成。写到断开的那头默认会收到 SIGPIPE、整个进程当场没了，头一次写时对整个进程关掉它。
/// 逐个描述符关（`SO_NOSIGPIPE`）关不严：接进来之前对端就断开的套接字，macOS 不让再设（EINVAL）。
@discardableResult
package func writeAll(_ fd: Int32, _ data: Data) -> Bool {
  _ = brokenPipeIsAnError
  return data.withUnsafeBytes { bytes in
    var offset = 0
    while offset < bytes.count {
      let wrote = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
      if wrote < 0 && errno == EINTR { continue }
      if wrote <= 0 { return false }
      offset += wrote
    }
    return true
  }
}

private let brokenPipeIsAnError: Void = { signal(SIGPIPE, SIG_IGN) }()
#endif
