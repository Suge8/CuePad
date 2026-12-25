#if canImport(AppKit)
import AppKit
public typealias CueImage = NSImage
#elseif canImport(UIKit)
import UIKit
public typealias CueImage = UIImage
#endif
