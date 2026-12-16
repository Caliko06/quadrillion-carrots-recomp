import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 3, let pid = Int32(args[1]) else { exit(2) }
let cmd = args[2]
func d(_ i: Int) -> Double { Double(args[i]) ?? 0 }

switch cmd {
case "key": // key <pid> <code> <hold_ms> [mods]
    let code = CGKeyCode(Int(args[3]) ?? 0)
    let hold = (args.count > 4 ? d(4) : 50) / 1000.0
    let src = CGEventSource(stateID: .privateState)
    let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
    let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
    down?.postToPid(pid)
    usleep(useconds_t(hold * 1_000_000))
    up?.postToPid(pid)
case "click": // click <pid> <x> <y>
    let x = d(3), y = d(4)
    let src = CGEventSource(stateID: .privateState)
    let p = CGPoint(x: x, y: y)
    let mv = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
    mv?.postToPid(pid)
    usleep(80_000)
    let dn = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
    dn?.postToPid(pid)
    usleep(80_000)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    up?.postToPid(pid)
case "mousedown", "mouseup":
    let x = d(3), y = d(4)
    let src = CGEventSource(stateID: .privateState)
    let t: CGEventType = cmd == "mousedown" ? .leftMouseDown : .leftMouseUp
    let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    e?.postToPid(pid)
case "move": // move <pid> <x> <y> <dx> <dy>
    let src = CGEventSource(stateID: .privateState)
    let p = CGPoint(x: d(3), y: d(4))
    let e = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
    e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(Int(d(5))))
    e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(Int(d(6))))
    e?.postToPid(pid)
case "drag": // drag <pid> <x> <y> <dx> <dy> <steps>
    let src = CGEventSource(stateID: .privateState)
    var p = CGPoint(x: d(3), y: d(4))
    let dx = d(5), dy = d(6), steps = Int(args.count > 7 ? Int(d(7)) : 10)
    for _ in 0..<steps {
        p.x += dx; p.y += dy
        let e = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
        e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(Int(dx)))
        e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(Int(dy)))
        e?.postToPid(pid)
        usleep(16_000)
    }
default:
    exit(2)
}
