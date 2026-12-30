import CoreText
import CueStore
import OSLog
import SwiftUI

/// 圆体-简随系统给、不预装，也不许打进包里（TN3214：苹果设计或授权的字体经系统取用）。启动时定一次用不用，用到一半整屏的字换一遍会跳：
/// Mac 上系统自己激活；iOS 上每次启动都要向系统再要一遍才认得出（要一遍约 110ms，不能卡在启动上），所以记下它的文件、下次启动直接登记（约 1ms）。
/// 头一次没有就向系统要，这一次先用系统字体，下次启动起用上。文件记在 App Group 里：灵动岛与锁屏卡在小组件的进程里画，那边登记同一个文件。
enum RoundedFace {
    nonisolated static let name = "STYuanti-SC-Regular"
    private nonisolated static let bold = "STYuanti-SC-Bold"
    private nonisolated static let fileKey = "RoundedFaceFile"

    private nonisolated static var defaults: UserDefaults {
        #if os(iOS)
        UserDefaults(suiteName: AppIdentity.appGroup)!
        #else
        .standard
        #endif
    }

    /// 不随动态字体放大的一档，给高度由系统封顶的地方
    static func fixed(_ size: CGFloat, bold: Bool = false) -> Font {
        let face: Font = ready ? .custom(name, fixedSize: size) : .system(size: size, design: .rounded)
        return face.weight(bold ? .semibold : .regular).monospacedDigit()
    }

    static let ready: Bool = {
        guard AppLanguage.isChinese else { return false }
        if installed { return true }
        // 以前记在 App 自己的偏好里：不接着认，更新后头一次启动整屏的字会变一次样
        if let path = defaults.string(forKey: fileKey) ?? UserDefaults.standard.string(forKey: fileKey) {
            CTFontManagerRegisterFontsForURL(URL(fileURLWithPath: path) as CFURL, .process, nil)
            if installed {
                defaults.set(path, forKey: fileKey)
                return true
            }
        }
        // 要字体可能堵住调用的线程（见 `installed`），不在主线程上要
        DispatchQueue.global(qos: .utility).async { fetch() }
        return false
    }()

    /// Mac 上只查系统已有的字体名单，不按名字建一个来试：机器上没有这款时系统当场去取，取不到就一直堵着调用的线程，而头一次问是在主线程画界面时——
    /// GitHub 的 runner 没有圆体-简，挂真窗口的测试堵满 120 秒的时限（运行 44678051442 的日志停在这一步）。iOS 上按名字试没卡过，照旧。
    private nonisolated static var installed: Bool {
        #if os(macOS)
        let available = Set(CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? [])
        return [name, bold].allSatisfy(available.contains)
        #else
        return [name, bold].allSatisfy { CTFontCopyPostScriptName(CTFontCreateWithName($0 as CFString, 0, nil)) as String == $0 }
        #endif
    }

    private nonisolated static func fetch() {
        let wanted = [name, bold].map { CTFontDescriptorCreateWithNameAndSize($0 as CFString, 0) } as CFArray
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(wanted, nil) { @Sendable state, progress in
            switch state {
            case .didFailWithError:
                let error = (progress as NSDictionary)[kCTFontDescriptorMatchingError]
                Logger(subsystem: AppIdentity.id, category: "font").error("圆体-简没下载下来：\(String(describing: error), privacy: .public)")
            case .didFinish:
                if let file = CTFontCopyAttribute(CTFontCreateWithName(name as CFString, 0, nil), kCTFontURLAttribute) as? URL {
                    defaults.set(file.path, forKey: fileKey)
                }
            default: break
            }
            return true
        }
    }
}
