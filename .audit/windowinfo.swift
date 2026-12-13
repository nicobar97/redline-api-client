import CoreGraphics
import Foundation
let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
if let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] {
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        if owner.contains("Redline") {
            let id = w[kCGWindowNumber as String] as? Int ?? 0
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let name = w[kCGWindowName as String] as? String ?? ""
            print("\(id)|\(name)|\(b["X"] ?? 0),\(b["Y"] ?? 0),\(b["Width"] ?? 0),\(b["Height"] ?? 0)")
        }
    }
}
