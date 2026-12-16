// Prints "pid windowID width height x y" of the biggest on-screen Wine game window.
import CoreGraphics
import Foundation

let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
var best: (area: Double, line: String)? = nil
for w in list {
    let owner = (w["kCGWindowOwnerName"] as? String ?? "").lowercased()
    let name = (w["kCGWindowName"] as? String ?? "").lowercased()
    guard owner.contains("wine") || owner.contains("quadrillion") && name.contains("quadrillion") else { continue }
    let b = w["kCGWindowBounds"] as! [String: Double]
    let width = b["Width"] ?? 0, height = b["Height"] ?? 0
    guard width >= 600, height >= 400 else { continue }
    let line = "\(w["kCGWindowOwnerPID"] as! Int) \(w["kCGWindowNumber"] as! Int) \(Int(width)) \(Int(height)) \(Int(b["X"] ?? 0)) \(Int(b["Y"] ?? 0))"
    if best == nil || width * height > best!.area { best = (width * height, line) }
}
guard let found = best else { exit(1) }
print(found.line)
