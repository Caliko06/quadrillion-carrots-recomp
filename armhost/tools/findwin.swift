// Prints "pid windowID width height x y" of the biggest on-screen Wine game window.
// --all: every window of those programs, any size, on screen or not (to see why none qualifies).
import CoreGraphics
import Foundation

let all = CommandLine.arguments.contains("--all")
let list = CGWindowListCopyWindowInfo(all ? [.optionAll] : [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
var best: (area: Double, line: String)? = nil
for w in list {
    let owner = (w["kCGWindowOwnerName"] as? String ?? "").lowercased()
    let name = (w["kCGWindowName"] as? String ?? "").lowercased()
    guard owner.contains("wine") || owner == "carrots" || owner.contains("quadrillion") && name.contains("quadrillion") else { continue }   // "carrots": the native build
    let b = w["kCGWindowBounds"] as! [String: Double]
    let width = b["Width"] ?? 0, height = b["Height"] ?? 0
    if all { print("\(w["kCGWindowOwnerPID"] as! Int) \(w["kCGWindowNumber"] as! Int) \(Int(width)) \(Int(height)) \(Int(b["X"] ?? 0)) \(Int(b["Y"] ?? 0)) onscreen=\(w["kCGWindowIsOnscreen"] as? Bool ?? false) layer=\(w["kCGWindowLayer"] as? Int ?? 0) '\(name)'"); continue }
    guard width >= 600, height >= 400 else { continue }
    let line = "\(w["kCGWindowOwnerPID"] as! Int) \(w["kCGWindowNumber"] as! Int) \(Int(width)) \(Int(height)) \(Int(b["X"] ?? 0)) \(Int(b["Y"] ?? 0))"
    if best == nil || width * height > best!.area { best = (width * height, line) }
}
if all { exit(0) }
guard let found = best else { exit(1) }
print(found.line)
