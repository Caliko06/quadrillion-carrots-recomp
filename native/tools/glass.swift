// What the player sees, not what the renderer counts. Captures the main display with ScreenCaptureKit, one sample per
// vsync, and reports the cadence of frames that actually changed on screen, or the time from an input to the first
// visible change. Events are posted to the game's process only, so the user's pointer never moves.
//   glass <pid> <out.tsv> still|pan|latency <seconds>
// Needs Screen Recording permission for the parent app. Keeps no images: only times and a change measure.
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

let a = CommandLine.arguments
guard a.count == 5, let pid = pid_t(a[1]), let secs = Double(a[4]), ["still", "pan", "latency"].contains(a[3]) else {
    print("usage: glass <pid> <out.tsv> still|pan|latency <seconds>"); exit(2)
}
let out = a[2], mode = a[3]
var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
func ms(_ t: UInt64) -> Double { Double(t) * Double(tb.numer) / Double(tb.denom) / 1e6 }

struct Frame { let t: Double; let status: Int; let diff: Double }

final class Sink: NSObject, SCStreamOutput, SCStreamDelegate {
    var frames: [Frame] = []
    var prev: [UInt8] = []
    let lock = NSLock()
    func stream(_ s: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = att[.status] as? Int else { return }
        let t = ms(att[.displayTime] as? UInt64 ?? mach_absolute_time())
        var diff = -1.0
        if raw == SCFrameStatus.complete.rawValue, let pb = sb.imageBuffer {
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
            let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            var cur = [UInt8](); cur.reserveCapacity(w * h / 4)
            for y in stride(from: 0, to: h, by: 2) { for x in stride(from: 0, to: w, by: 2) { cur.append(p[y * row + x * 4 + 1]) } }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            if prev.count == cur.count { var sum = 0; for i in cur.indices { sum += abs(Int(cur[i]) - Int(prev[i])) }; diff = Double(sum) / Double(cur.count) }
            prev = cur
        }
        lock.lock(); frames.append(Frame(t: t, status: raw, diff: diff)); lock.unlock()
    }
}

func pct(_ v: [Double], _ q: Double) -> Double { let s = v.sorted(); return s.isEmpty ? .nan : s[min(s.count - 1, Int(q * Double(s.count)))] }

let src = CGEventSource(stateID: .privateState)
let center = CGPoint(x: CGDisplayBounds(CGMainDisplayID()).midX, y: CGDisplayBounds(CGMainDisplayID()).midY)
func look(_ dx: Int, _ dy: Int) {
    let e = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)
    e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx)); e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy)); e?.postToPid(pid)
}

Task {
    do {
        NSRunningApplication(processIdentifier: pid)?.activate()
        try await Task.sleep(nanoseconds: 500_000_000)
        let content = try await SCShareableContent.current
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { print("no display"); exit(3) }
        let cfg = SCStreamConfiguration()
        cfg.width = 480; cfg.height = 270; cfg.pixelFormat = kCVPixelFormatType_32BGRA; cfg.showsCursor = false
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 240); cfg.queueDepth = 8
        let sink = Sink()
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: cfg, delegate: sink)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "glass", qos: .userInteractive))
        try await stream.startCapture()
        let start = mach_absolute_time()
        var events: [Double] = []
        var k = 0
        while ms(mach_absolute_time() - start) < secs * 1000 {
            switch mode {
            case "pan":      // sweep the camera left and right, two events per frame, like a mouse in the hand
                look((Int(ms(mach_absolute_time() - start)) / 2500) % 2 == 0 ? 4 : -4, 0); try await Task.sleep(nanoseconds: 8_000_000)
            case "latency":  // one large camera step, then quiet, at random phase against the display
                try await Task.sleep(nanoseconds: UInt64.random(in: 500_000_000...800_000_000))
                events.append(ms(mach_absolute_time())); look(k % 2 == 0 ? 400 : -400, 0); k += 1
            default: try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        try? await stream.stopCapture()   // sometimes -3808 "already stopped"; the samples are still good
        sink.lock.lock(); let frames = sink.frames; sink.lock.unlock()
        var text = frames.map { String(format: "F %.3f %d %.3f", $0.t, $0.status, $0.diff) }
        text += events.map { String(format: "E %.3f", $0) }
        try text.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let changed = frames.filter { $0.status == SCFrameStatus.complete.rawValue && $0.diff > 0.02 }
        let gaps = zip(changed.dropFirst(), changed).map { $0.t - $1.t }
        let vsync = 1000.0 / Double(CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate ?? 60)
        print(String(format: "glass %@: game frontmost %@ | samples %d, changed %d over %.1f s = %.1f shown fps", mode, front ? "yes" : "NO", frames.count, changed.count, secs, Double(changed.count) / secs))
        if !gaps.isEmpty {
            let late = gaps.filter { $0 > 1.5 * vsync }.count, long = gaps.filter { $0 > 2.5 * vsync }.count
            print(String(format: "  frame on screen every: p50 %.1f p95 %.1f p99 %.1f max %.1f ms | held 2+ refreshes %.1f%% (3+: %.1f%%)", pct(gaps, 0.5), pct(gaps, 0.95), pct(gaps, 0.99), gaps.max()!, 100 * Double(late) / Double(gaps.count), 100 * Double(long) / Double(gaps.count)))
        }
        if mode == "latency" {
            let quiet = pct(frames.filter { $0.diff >= 0 }.map { $0.diff }, 0.5)
            let thr = max(3 * quiet, 4.0)
            let lat = events.compactMap { e in frames.first { $0.t > e && $0.diff > thr }.map { $0.t - e }.flatMap { $0 < 400 ? $0 : nil } }
            print(String(format: "  input to screen: %d/%d seen | p50 %.1f p90 %.1f min %.1f max %.1f ms (change threshold %.1f, quiet %.2f)", lat.count, events.count, pct(lat, 0.5), pct(lat, 0.9), lat.min() ?? .nan, lat.max() ?? .nan, thr, quiet))
        }
        exit(0)
    } catch { print("glass failed: \(error)"); exit(1) }
}
RunLoop.main.run()
