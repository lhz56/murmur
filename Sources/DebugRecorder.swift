import AppKit
import ScreenCaptureKit

/// Testing only (Murmur started with --debug-requests): records the screen under the
/// pointer to a movie, Murmur's own pill, cards and cursor included, for demos.
@MainActor
final class DebugRecorder: NSObject, SCRecordingOutputDelegate {
    private var stream: SCStream?

    func start(_ url: URL) async {
        await stop()
        do {
            guard let screen = ScreenGrab.currentScreen,
                  let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == number }) else { return }
            let configuration = SCStreamConfiguration()
            let scale = Int(screen.backingScaleFactor)
            configuration.width = display.width * scale
            configuration.height = display.height * scale
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            configuration.showsCursor = true
            let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: nil)
            let output = SCRecordingOutputConfiguration()
            output.outputURL = url
            output.outputFileType = .mov
            output.videoCodecType = .h264
            try? FileManager.default.removeItem(at: url)
            try stream.addRecordingOutput(SCRecordingOutput(configuration: output, delegate: self))
            try await stream.startCapture()
            self.stream = stream
            RequestTrace.log("recording to \(url.path)")
        } catch { RequestTrace.log("recording failed: \(error.localizedDescription)") }
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        RequestTrace.log("recording stopped")
    }
}
