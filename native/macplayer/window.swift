import CoreGraphics
import Foundation

let target = Int(CommandLine.arguments[1])!
let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as! [[String: Any]]
for window in windows {
    guard window["kCGWindowOwnerPID"] as? Int == target,
          window["kCGWindowLayer"] as? Int == 0,
          let bounds = window["kCGWindowBounds"] as? [String: Double],
          (bounds["Width"] ?? 0) >= 600 else { continue }
    print(window["kCGWindowNumber"] as! Int)
    exit(0)
}
exit(1)
