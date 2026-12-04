import SwiftUI
import AppKit

// Renders the Ask pointer (flight, lock-on, clicks) frame by frame over a
// backdrop, for checking its motion. Run: Tools/RenderPointer.sh BACKDROP.png OUTPUT_DIR

@main struct RenderPointer {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let backdrop = NSImage(contentsOfFile: CommandLine.arguments[1])!
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        // Points are AppKit coordinates (y up), like the real overlay.
        func spot(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: 1080 - y) }
        let overlay = PointerOverlay()
        overlay.onScreen = false
        var mouse = spot(1180, 900)
        overlay.mouseOverride = mouse

        // A session: the pointer waits by the mouse, follows it, points at three things, presses, comes back.
        let toggle = spot(1758, 225), privacy = spot(800, 697), fileVault = spot(1290, 500), turnOn = spot(1700, 640)
        var script: [(Double, () -> Void)] = [
            (0.0, { overlay.setCompanion(true, now: 0) }),
            (1.6, { overlay.busy = true; overlay.point(at: toggle, "Bluetooth", now: 1.6) }),
            (2.5, { overlay.press(at: toggle, ok: true, now: 2.5) }),
            (3.4, { overlay.point(at: privacy, "Privacy & Security", now: 3.4) }),
            (4.4, { overlay.press(at: privacy, ok: true, now: 4.4) }),
            (5.2, { overlay.point(at: fileVault, "FileVault", now: 5.2) }),
            (6.4, { overlay.point(at: turnOn, "Turn On…", now: 6.4) }),
            (7.3, { overlay.press(at: turnOn, ok: false, now: 7.3) }),
            (8.4, { overlay.busy = false; overlay.clear(now: 8.4) }),
        ]
        let fps = 60.0, duration = 10.5
        for index in 0..<Int(duration * fps) {
            let t = Double(index) / fps
            while let first = script.first, first.0 <= t { first.1(); script.removeFirst() }
            // You move the mouse a little at the start and at the end; the pointer follows.
            if t < 1.4 { mouse = spot(1180 + 260 * Motion.easeOut(t / 1.4), 900 - 120 * Motion.easeOut(t / 1.4)) }
            if t > 9.2 { mouse = spot(1440 - 300 * Motion.easeOut((t - 9.2) / 1.0), 780) }
            overlay.mouseOverride = mouse
            let view = ZStack(alignment: .topLeading) {
                Image(nsImage: backdrop).resizable().frame(width: 1920, height: 1080)
                PointerFrame(overlay: overlay, frame: frame, t: t)
            }
            .frame(width: 1920, height: 1080)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            guard let image = renderer.cgImage else { continue }
            let rep = NSBitmapImageRep(cgImage: image)
            try! rep.representation(using: .png, properties: [:])!
                .write(to: output.appendingPathComponent(String(format: "f%04d.png", index)))
        }
    }
}
