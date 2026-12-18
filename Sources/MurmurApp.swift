import AppKit
import SwiftUI
import UserNotifications
import Carbon
import Combine
import ApplicationServices

@MainActor
final class GlobalShortcut {
    private var hotKey: EventHotKeyRef?
    private var escapeKey: EventHotKeyRef?
    private var pasteKey: EventHotKeyRef?
    private var editKey: EventHotKeyRef?
    private var typeKey: EventHotKeyRef?
    private var commandKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    /// The Commands shortcut went down (true) or up (false).
    var onCommandKey: ((Bool) -> Void)?
    var onToggle: (() -> Void)?
    var onEscape: (() -> Void)?
    var onPasteLast: (() -> Void)?
    var onEdit: (() -> Void)?
    var onTypeLast: (() -> Void)?

    func register() -> OSStatus {
        var specifications = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                              EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context -> OSStatus in
            guard let context, let event else { return noErr }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            var identifier = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            if identifier.id == 6 { shortcut.onCommandKey?(!released); return noErr }
            if released { return noErr }
            if identifier.id == 1 { shortcut.onToggle?() }
            if identifier.id == 2 { shortcut.onEscape?() }
            if identifier.id == 3 { shortcut.onPasteLast?() }
            if identifier.id == 4 { shortcut.onEdit?() }
            if identifier.id == 5 { shortcut.onTypeLast?() }
            return noErr
        }, 2, &specifications, Unmanaged.passUnretained(self).toOpaque(), &handler)
        // Paste Last Transcript (Control-Option-V) is optional; a conflict leaves it unregistered.
        RegisterEventHotKey(9, UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4D524D52, id: 3), GetApplicationEventTarget(), 0, &pasteKey)
        // Edit Selection by Voice (Control-Option-E) is optional too.
        RegisterEventHotKey(14, UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4D524D52, id: 4), GetApplicationEventTarget(), 0, &editKey)
        // Type Last Transcript (Control-Option-T), for apps that block paste.
        RegisterEventHotKey(17, UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4D524D52, id: 5), GetApplicationEventTarget(), 0, &typeKey)
        return RegisterEventHotKey(49, UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x4D524D52, id: 1), GetApplicationEventTarget(), 0, &hotKey)
    }

    func setRecording(_ recording: Bool) {
        if recording, escapeKey == nil {
            RegisterEventHotKey(53, 0, EventHotKeyID(signature: 0x4D524D52, id: 2), GetApplicationEventTarget(), 0, &escapeKey)
        } else if !recording, let escapeKey {
            UnregisterEventHotKey(escapeKey); self.escapeKey = nil
        }
    }
    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let escapeKey { UnregisterEventHotKey(escapeKey) }
        if let pasteKey { UnregisterEventHotKey(pasteKey) }
        if let editKey { UnregisterEventHotKey(editKey) }
        if let typeKey { UnregisterEventHotKey(typeKey) }
        if let commandKey { UnregisterEventHotKey(commandKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private var window: NSWindow!
    private var panel: FloatingPanel!
    private var statusItem: NSStatusItem!
    private let shortcut = GlobalShortcut()
    private let fnShortcut = FnShortcut()
    /// Space + Down Arrow: Commands.
    private let commandChord = CommandChordShortcut()
    private var permissionTimer: Timer?
    private var subscriptions = Set<AnyCancellable>()
    let model = AppModel(preview: CommandLine.arguments.contains("--preview"))
    private var launchedAtLogin = false
    private var ducking: AudioDucking?
    private var palette: KeyPanel!
    private var promptPanel: FloatingPanel!
    private var pillPanel: FloatingPanel!
    private var askPanel: FloatingPanel!
    private var agentPill: FloatingPanel!
    private var agentShelf: FloatingPanel!
    private var agentScreen: NSScreen?
    private let pointer = PointerOverlay()
    /// This press finished a hands-free question, so its release does nothing more.
    private var askPressSent = false
    private var commandKeyDownAt: TimeInterval?
    private var commandHoldTask: Task<Void, Never>?
    private var liveTextTimer: Timer?

    // MARK: Notifications

    /// Timers and "notes ready" show even while Murmur is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Clicking "Notes ready" opens that meeting.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let identifier = response.notification.request.identifier
        if identifier == "mac-health" {
            await MainActor.run {
                model.section = .health
                openLibrary()
            }
            return
        }
        guard identifier.hasPrefix("meeting-"), let id = UUID(uuidString: String(identifier.dropFirst(8))) else { return }
        await MainActor.run {
            model.meetings.selectedID = id
            model.section = .meetings
            openLibrary()
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        launchedAtLogin = LaunchAtLogin.launchedAsLoginItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        makeMenu()
        makeWindow()
        makeHUD()
        makePalette()
        makeMeetingPanels()
        makeAskPanel()
        makeAgentPanels()
        makeStatusItem()
        model.showWindow = { [weak self] in self?.openLibrary() }
        UNUserNotificationCenter.current().delegate = self
        model.showHUD = { [weak self] capturesEscape in
            if capturesEscape { self?.shortcut.setRecording(true) }
            self?.showRecorder()
        }
        model.hideHUD = { [weak self] in self?.panel.orderOut(nil) }
        if !model.isPreview { ducking = AudioDucking() }
        model.onRecordingChanged = { [weak self] recording in
            guard let self else { return }
            if recording, model.preferences.duckAudio { ducking?.duck() } else if !recording { ducking?.restore() }
            self.shortcut.setRecording(recording || self.model.agent.isOn)
            self.updateStatusItem(recording: recording || self.model.meetings.liveID != nil)
        }
        AgentInput.escapeShortcut = { [weak self] on in
            guard let self else { return }
            self.shortcut.setRecording(on && (self.model.agent.isOn || self.model.speech.phase == .recording))
        }
        shortcut.onToggle = { [weak self] in self?.model.toggleRecording() }
        commandChord.onChord = { [weak self] down in self?.commandKey(down) }
        // Space + ↓ is the one key for asking and doing; Space + ↑ does the same, for old habits.
        commandChord.onAskChord = { [weak self] down in self?.commandKey(down) }
        model.openCommands = { [weak self] in self?.showPalette() }
        model.askNow = { [weak self] in self?.askAboutScreen() }
        model.commands.close = { [weak self] in self?.hidePalette() }
        model.commands.reopen = { [weak self] in self?.showPalette(fresh: false) }
        model.meetings.onDetectedChanged = { [weak self] call in self?.updatePrompt(call) }
        model.meetings.onLiveChanged = { [weak self] live in
            self?.updatePill(live)
            self?.updateStatusItem(recording: live || self?.model.speech.phase == .recording)
        }
        shortcut.onEscape = { [weak self] in
            guard let self else { return }
            if model.agent.isOn { model.agent.cancel() }
            else if model.assistant.isActive { model.assistant.cancel() } else { model.cancelRecording() }
        }
        shortcut.onPasteLast = { [weak self] in self?.model.pasteLastTranscript() }
        shortcut.onEdit = { [weak self] in self?.model.toggleEditRecording() }
        shortcut.onTypeLast = { [weak self] in self?.model.typeLastTranscript() }
        fnShortcut.behavior = { [weak self] in self?.model.preferences.fnBehavior ?? .hold }
        fnShortcut.trigger = { [weak self] in self?.model.preferences.dictationKey ?? .control }
        fnShortcut.enabled = { [weak self] in
            guard let self else { return false }
            return !model.isPreview && model.preferences.fnEnabled
        }
        fnShortcut.isBusy = { [weak self] in self?.model.speech.phase.isBusy ?? false }
        fnShortcut.onAction = { [weak self] action in self?.model.handleFn(action) }
        fnShortcut.onAvailability = { [weak self] available in
            if self?.model.fnAvailable != available { self?.model.fnAvailable = available }
        }
        fnShortcut.onFnSignal = { [weak self] down in
            guard let self, down else { return }
            model.fnSignalSeen = true
            if model.isTestingFn { model.fnTestPresses += 1 }
        }
        fnShortcut.mouseButton = { [weak self] in self?.model.preferences.mouseButton ?? 0 }
        fnShortcut.onMouse = { [weak self] down in self?.model.handleFn(down ? .startHold : .finishHold) }
        model.preferences.$mouseButton.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.fnShortcut.refresh() }
        }.store(in: &subscriptions)
        model.refreshFn = { [weak self] in self?.fnShortcut.refresh() }
        model.resetFnInput = { [weak self] in self?.fnShortcut.resetInput() }
        model.preferences.$fnEnabled.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.fnShortcut.refresh() }
        }.store(in: &subscriptions)
        model.preferences.$dictationKey.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.model.fnSignalSeen = false
                self?.fnShortcut.refresh()
            }
        }.store(in: &subscriptions)
        if !model.isPreview {
            fnShortcut.refresh()
            commandChord.start()
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.model.accessibilityEnabled != AXIsProcessTrusted() { self.model.refreshPermissions() }
                    if self.model.accessibilityEnabled && self.model.preferences.fnEnabled && !self.model.fnAvailable { self.fnShortcut.refresh() }
                    if self.model.accessibilityEnabled && !self.commandChord.isRunning { self.commandChord.start() }
                }
            }
        }
        if !model.isPreview { model.cleanUpOldAudio() }
        if !model.isPreview, model.preferences.checkForUpdates { Task { await model.updates.check() } }
        if !model.isPreview {
            model.health.enabled = { [weak self] in self?.model.preferences.macHealth ?? false }
            model.health.onDanger = { [weak self] reading in self?.model.flashHealthWarning(reading) }
            model.health.start()
        }
        if !model.isPreview, shortcut.register() != noErr {
            model.errorMessage = "Control Option Space is already used by another app. Close that app to use Murmur’s global shortcut. Recording from Murmur still works."
        }
        // At login, start quietly in the menu bar; the shortcut is what matters.
        if !model.isPreview && !model.preferences.onboarded && !CommandLine.arguments.contains("--smoke-test") {
            model.showOnboarding = true
        }
        if !launchedAtLogin || model.showOnboarding { openLibrary() }
        if model.isPreview && CommandLine.arguments.contains("--island-preview") { previewIsland() }
        if model.isPreview && CommandLine.arguments.contains("--pointer-preview") { previewPointer() }
        // Testing only: run typed requests through Space + ↓ and log each step. Off unless started with this flag.
        if CommandLine.arguments.contains("--debug-requests") {
            RequestTrace.enabled = true
            DistributedNotificationCenter.default().addObserver(forName: .init("app.murmur.debug.request"), object: nil, queue: .main) { [weak self] note in
                guard let text = note.object as? String else { return }
                MainActor.assumeIsolated {
                    guard let model = self?.model else { return }
                    if model.agent.enabled { model.agent.debugRun(text) } else { model.assistant.debugRun(text) }
                }
            }
            let recorder = DebugRecorder()
            DistributedNotificationCenter.default().addObserver(forName: .init("app.murmur.debug.record"), object: nil, queue: .main) { note in
                let path = note.object as? String ?? ""
                Task { @MainActor in
                    if path == "stop" { await recorder.stop() } else { await recorder.start(URL(fileURLWithPath: path)) }
                }
            }
            DistributedNotificationCenter.default().addObserver(forName: .init("app.murmur.debug.survey"), object: nil, queue: .main) { note in
                guard let name = note.object as? String else { return }
                Task { @MainActor in RequestTrace.log(await ScreenClick.survey(appNamed: name)) }
            }
        }
        if CommandLine.arguments.contains("--smoke-test") {
            print("MURMUR_SMOKE_OK: window=\(window.frame.width)x\(window.frame.height), history=\(model.transcripts.count), root=\(model.storage.root.path)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
        }
    }

    private func makeWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = model.isPreview ? "Murmur · Preview" : "Murmur"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 980, height: 640)
        window.backgroundColor = .adaptive(light: 0xFFFFFF, dark: 0x191919)
        window.contentView = NSHostingView(rootView: MainView(model: model))
        window.delegate = self
        window.setFrameAutosaveName(model.isPreview ? "MurmurPreview" : "MurmurMain")
        window.center()
    }

    /// Plays pointing and clicking on screen, for checking how it looks and feels.
    private func previewPointer() {
        Task {
            guard let frame = NSScreen.main?.frame else { return }
            func spot(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y) }
            for _ in 0..<6 {
                try? await Task.sleep(for: .milliseconds(600))
                pointer.show([(spot(0.62, 0.7), "Bluetooth")])
                try? await Task.sleep(for: .milliseconds(1300))
                pointer.press(at: spot(0.62, 0.7), ok: true)
                try? await Task.sleep(for: .milliseconds(1500))
                pointer.clear()
                try? await Task.sleep(for: .milliseconds(700))
                pointer.show([(spot(0.2, 0.8), "Privacy & Security"), (spot(0.5, 0.45), "FileVault"), (spot(0.8, 0.3), "Turn On…")])
                try? await Task.sleep(for: .milliseconds(3200))
                pointer.press(at: spot(0.8, 0.3), ok: false)
                try? await Task.sleep(for: .milliseconds(1400))
                pointer.clear()
            }
        }
    }

    private func previewIsland() {
        Task {
            for _ in 0..<12 {
                model.hudMessage = nil; model.hudVisible = true
                model.speech.liveText = ""; model.speech.phase = .preparing
                showRecorder()
                try? await Task.sleep(for: .milliseconds(850))
                model.speech.phase = .recording; model.playSound("start")
                for index in 0..<36 {
                    model.speech.elapsed = Double(index) / 5
                    model.speech.level = Float(0.35 + 0.35 * abs(sin(Double(index) * 0.7)))
                    if index > 5 { model.speech.liveText = "A little less typing. A lot more you. Every thought, safely at home on your Mac." }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                model.speech.phase = .finishing
                try? await Task.sleep(for: .milliseconds(700))
                model.speech.phase = .idle; model.hudMessage = "Saved · 18 words"; model.playSound("finish")
                try? await Task.sleep(for: .milliseconds(1200))
                model.hudVisible = false
                try? await Task.sleep(for: .milliseconds(650))
            }
            panel.orderOut(nil)
        }
    }

    private func makeHUD() {
        panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 170),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: RecorderHUD(model: model, speech: model.speech))
    }
    private func showRecorder() {
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 240, y: frame.minY + 20))
        }
        panel.orderFrontRegardless()
    }

    // MARK: Commands palette

    private func makePalette() {
        palette = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620),
                           styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        palette.isFloatingPanel = true
        palette.level = .modalPanel
        palette.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        palette.backgroundColor = .clear
        palette.isOpaque = false
        palette.hasShadow = false
        palette.hidesOnDeactivate = false
        palette.isReleasedWhenClosed = false
        palette.onEscape = { [weak self] in self?.paletteEscape() }
        let host = NSHostingView(rootView: CommandPaletteView(center: model.commands, speech: model.speech)
            .frame(width: 720, height: 620, alignment: .top))
        palette.contentView = host
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: palette, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.palette.isVisible, self.model.commands.phase != .listening else { return }
                self.hidePalette()
            }
        }
    }

    /// `fresh: false` shows it as it is, e.g. with "Which WorkLoom?" choices.
    private func showPalette(fresh: Bool = true) {
        guard !palette.isVisible else { NotificationCenter.default.post(name: .murmurPaletteFocus, object: nil); return }
        let center = model.commands
        if fresh {
            let preset = center.query
            center.prepare()
            if !preset.isEmpty { center.query = preset }
        }
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            palette.setFrameOrigin(NSPoint(x: frame.midX - 360, y: frame.maxY - frame.height * 0.2 - 620))
        }
        center.isOpen = true
        palette.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .murmurPaletteFocus, object: nil)
    }

    private func hidePalette() {
        guard palette.isVisible else { return }
        // Closing while Murmur is still working out a request means "never mind".
        if model.commands.phase == .listening || model.commands.phase == .thinking { model.commands.cancel() }
        model.commands.isOpen = false
        palette.orderOut(nil)
        liveTextTimer?.invalidate(); liveTextTimer = nil
    }

    private func paletteEscape() {
        let center = model.commands
        if center.pendingConfirmation != nil { center.pendingConfirmation = nil; return }
        if center.phase == .listening { center.cancel(); return }
        if !center.query.isEmpty { center.query = ""; return }
        hidePalette()
    }

    /// Tap Space + Down Arrow to type; hold them to speak and let go to run.
    /// Space + ↓: hold and talk. Ask about the screen, or say what to do ("open T3 Code,
    /// open the thread called launch notes and type ship it"): what Murmur can do itself
    /// runs at once on this Mac, the rest goes to Ask. A quick tap opens the palette to type.
    private func commandKey(_ down: Bool) {
        let assistant = model.assistant
        guard assistant.enabled else { paletteKey(down); return }
        if model.agent.enabled { agentKey(down); return }
        let now = ProcessInfo.processInfo.systemUptime
        if down {
            guard commandKeyDownAt == nil else { return }
            commandKeyDownAt = now
            // Murmur was already listening for a follow-up: now you're holding the key.
            if assistant.isListening, assistant.autoListening { assistant.takeOver(); return }
            if assistant.isListening, assistant.handsFree { assistant.end(); askPressSent = true; return }
            pendingToggleClose = palette.isVisible
            // Dictating, or a meeting has the microphone: one job at a time.
            guard model.speech.phase == .idle, model.activeID == nil, !model.commandListening else { return }
            assistant.begin(showAfter: 0.18)
        } else {
            let held = commandKeyDownAt.map { now - $0 } ?? 0
            commandKeyDownAt = nil
            if askPressSent { askPressSent = false; return }
            let toggling = pendingToggleClose
            pendingToggleClose = false
            if held < 0.2 {
                // A tap: open the palette to type (or close it, if it was open).
                if assistant.isListening { assistant.cancel() }
                if toggling { hidePalette() } else { showPalette() }
                return
            }
            if palette.isVisible { hidePalette() }
            if assistant.isListening { assistant.end() }
        }
    }

    /// Space + ↓ with the agent: hold to talk (a session opens, and stays open until End
    /// or Esc), let go to send. A quick tap with no session open is the palette, to type.
    private func agentKey(_ down: Bool) {
        let agent = model.agent
        let now = ProcessInfo.processInfo.systemUptime
        if down {
            guard commandKeyDownAt == nil else { return }
            commandKeyDownAt = now
            agentWasOn = agent.isOn
            pendingToggleClose = palette.isVisible
            // Dictating, or a meeting has the microphone: one job at a time.
            guard model.activeID == nil, agent.isOn || (model.speech.phase == .idle && !model.commandListening) else { return }
            agent.begin()
        } else {
            let held = commandKeyDownAt.map { now - $0 } ?? 0
            commandKeyDownAt = nil
            let toggling = pendingToggleClose
            pendingToggleClose = false
            if held < 0.2, !agentWasOn {
                agent.endSession()
                if toggling { hidePalette() } else { showPalette() }
                return
            }
            if palette.isVisible { hidePalette() }
            agent.end()
        }
    }
    private var agentWasOn = false

    /// Space + ↓ when Ask is turned off: the Commands palette, as before.
    private func paletteKey(_ down: Bool) {
        let center = model.commands
        if down {
            guard commandKeyDownAt == nil else { return }
            commandKeyDownAt = ProcessInfo.processInfo.systemUptime
            let wasOpen = palette.isVisible
            if !wasOpen { showPalette() }
            commandHoldTask?.cancel()
            commandHoldTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, self.commandKeyDownAt != nil else { return }
                guard self.model.speech.phase == .idle, self.model.activeID == nil else { return }
                center.beginListening()
            }
            if wasOpen { pendingToggleClose = true }
        } else {
            let heldFor = commandKeyDownAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
            commandKeyDownAt = nil
            commandHoldTask?.cancel()
            if center.phase == .listening { center.endListening(); pendingToggleClose = false; return }
            // A quick second tap closes the palette.
            if pendingToggleClose, heldFor < 0.2 { hidePalette() }
            pendingToggleClose = false
        }
    }
    private var pendingToggleClose = false

    // MARK: Ask

    private func makeAskPanel() {
        let size = AssistantBubble.size
        askPanel = FloatingPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        askPanel.isFloatingPanel = true; askPanel.level = .floating
        askPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        askPanel.backgroundColor = .clear; askPanel.isOpaque = false; askPanel.hasShadow = false
        askPanel.hidesOnDeactivate = false
        // It rides next to your cursor, so clicks go straight through to what's under it.
        askPanel.ignoresMouseEvents = true
        askPanel.contentView = NSHostingView(rootView: AssistantBubble(center: model.assistant, speech: model.speech, placement: askPlacement))
        let assistant = model.assistant
        assistant.show = { [weak self] in self?.showAskPanel() }
        assistant.hide = { [weak self] in
            guard let self else { return }
            askPanel.orderOut(nil)
            askFollow?.invalidate(); askFollow = nil
            if model.speech.phase != .recording { shortcut.setRecording(false) }
        }
        assistant.pointAt = { [weak self] points in self?.pointer.show(points) }
        assistant.clearPoints = { [weak self] in self?.pointer.clear() }
        assistant.showClick = { [weak self] point, ok in self?.pointer.press(at: point, ok: ok) }
        model.commands.pressed = { [weak self] point in self?.pointer.press(at: point, ok: true) }
    }

    private func showAskPanel() {
        placeAskPanel()
        askPanel.orderFrontRegardless()
        if askFollow == nil {
            // Glued to the cursor, every frame.
            let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.placeAskPanel() }
            }
            RunLoop.main.add(timer, forMode: .common)
            askFollow = timer
        }
        // Esc closes it, like the recording pill.
        shortcut.setRecording(true)
    }

    private var askFollow: Timer?
    private let askPlacement = CompanionPlacement()
    private var askMouse: NSPoint?

    /// Just right of and below the cursor, flipping to the other side near an edge.
    private func placeAskPanel() {
        let mouse = NSEvent.mouseLocation
        guard mouse != askMouse || !askPanel.isVisible else { return }
        askMouse = mouse
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame, size = AssistantBubble.size
        let gapX: CGFloat = 16, gapY: CGFloat = 14
        // Room for a typical card (not the whole window) decides the side; it only flips back with some slack.
        let card = CGSize(width: 300, height: 150)
        let right = askPlacement.right ? mouse.x + gapX + card.width <= visible.maxX : mouse.x + gapX + card.width + 40 <= visible.maxX
        let below = askPlacement.below ? mouse.y - gapY - card.height >= visible.minY : mouse.y - gapY - card.height - 30 >= visible.minY
        if askPlacement.right != right { askPlacement.right = right }
        if askPlacement.below != below { askPlacement.below = below }
        var origin = NSPoint(x: right ? mouse.x + gapX : mouse.x - gapX - size.width,
                             y: below ? mouse.y - gapY - size.height : mouse.y + gapY)
        origin.x = min(max(origin.x, visible.minX - (right ? 0 : size.width - card.width)), visible.maxX - (right ? card.width : size.width))
        origin.y = min(max(origin.y, visible.minY - (below ? size.height - card.height : 0)), visible.maxY - (below ? size.height : card.height))
        askPanel.setFrameOrigin(origin)
    }

    @objc private func askAboutScreen() {
        if model.assistant.enabled, model.agent.enabled {
            if model.agent.isOn { model.agent.endSession() }
            else if model.speech.phase == .idle, model.activeID == nil, !model.commandListening { model.agent.start() }
            return
        }
        let assistant = model.assistant
        if assistant.isListening { assistant.end(); return }
        guard assistant.enabled else { model.settingsPane = .assistant; openSettings(); return }
        guard model.speech.phase == .idle, model.activeID == nil, !model.commandListening else { return }
        assistant.begin(handsFree: true)
    }

    // MARK: The agent's pill and cards

    private func makeAgentPanels() {
        func make(_ view: some View) -> FloatingPanel {
            let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
            panel.isFloatingPanel = true; panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.contentView = NSHostingView(rootView: view)
            return panel
        }
        let session = model.agent
        agentPill = make(AgentPill(session: session, speech: model.speech))
        agentShelf = make(AgentShelf(session: session))
        session.show = { [weak self] in self?.showAgent() }
        session.hide = { [weak self] in self?.hideAgent() }
        session.clearPointer = { [weak self] in self?.pointer.clear() }
        session.toolbox.pointAt = { [weak self] point, label in self?.pointer.point(at: point, label) }
        session.toolbox.pressed = { [weak self] point in self?.pointer.press(at: point, ok: true) }
        session.quick.pointAt = { [weak self] point, label in self?.pointer.point(at: point, label) }
        session.quick.pressed = { [weak self] point in self?.pointer.press(at: point, ok: true) }
        session.$working.sink { [weak self] working in self?.pointer.busy = working }.store(in: &subscriptions)
        // Cards come and go: the windows follow their content, so nothing else on screen is blocked.
        session.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.layoutAgent() } }
        }.store(in: &subscriptions)
    }

    private func showAgent() {
        agentScreen = ScreenGrab.currentScreen
        layoutAgent()
        agentPill.alphaValue = 1; agentShelf.alphaValue = 1
        agentPill.orderFrontRegardless()
        agentShelf.orderFrontRegardless()
        shortcut.setRecording(true)
        pointer.setCompanion(true)
    }

    private func hideAgent() {
        pointer.setCompanion(false)
        pointer.clear()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            agentPill.animator().alphaValue = 0
            agentShelf.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.model.agent.isOn else { return }
                self.agentPill.orderOut(nil); self.agentShelf.orderOut(nil)
            }
        })
        if model.speech.phase != .recording { shortcut.setRecording(false) }
    }

    private func layoutAgent() {
        guard model.agent.isOn, let screen = agentScreen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        if let view = agentPill.contentView {
            let size = view.fittingSize
            let frame = NSRect(x: (screen.frame.midX - size.width / 2).rounded(), y: visible.maxY - size.height + 4, width: size.width, height: size.height)
            if agentPill.frame != frame { agentPill.setFrame(frame, display: true) }
        }
        if let view = agentShelf.contentView {
            let size = model.agent.cards.isEmpty ? .zero : view.fittingSize
            let frame = NSRect(x: visible.minX + 4, y: visible.maxY - 46 - size.height, width: max(size.width, 1), height: max(size.height, 1))
            if agentShelf.frame != frame { agentShelf.setFrame(frame, display: true) }
        }
    }

    // MARK: Meeting panels

    private func makeMeetingPanels() {
        promptPanel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 412, height: 94),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        pillPanel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 56),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        for panel in [promptPanel!, pillPanel!] {
            panel.isFloatingPanel = true; panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
            panel.hidesOnDeactivate = false; panel.isMovableByWindowBackground = true
        }
        promptPanel.contentView = NSHostingView(rootView: MeetingPromptView(center: model.meetings).frame(width: 412, height: 94))
        pillPanel.contentView = NSHostingView(rootView: MeetingPillView(center: model.meetings) { [weak self] in
            self?.model.section = .meetings; self?.model.meetings.selectedID = self?.model.meetings.liveID; self?.openLibrary()
        }.frame(width: 230, height: 56, alignment: .trailing))
    }

    private var promptDismissTask: Task<Void, Never>?
    private func updatePrompt(_ call: MeetingCenter.DetectedCall?) {
        promptDismissTask?.cancel()
        guard call != nil else { promptPanel.orderOut(nil); return }
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            promptPanel.setFrameOrigin(NSPoint(x: frame.maxX - 412 - 8, y: frame.maxY - 94 - 4))
        }
        promptPanel.orderFrontRegardless()
        playSound("start")
        // The offer goes away on its own; the call keeps going either way.
        promptDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled else { return }
            self?.model.meetings.dismissDetected()
        }
    }

    private func playSound(_ name: String) { model.playSound(name) }

    private func updatePill(_ live: Bool) {
        guard live else { pillPanel.orderOut(nil); return }
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            pillPanel.setFrameOrigin(NSPoint(x: frame.maxX - 230 - 6, y: frame.maxY - 56 - 4))
        }
        pillPanel.orderFrontRegardless()
    }

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusItem(recording: false)
    }

    private func updateStatusItem(recording: Bool) {
        statusItem.button?.image = MenuBarGlyph.image(recording: recording)
        statusItem.button?.toolTip = recording ? "Murmur is listening · Control Option Space to finish" : "Murmur · Control Option Space to talk"
    }

    /// Rebuilt each time it opens, so it always reflects the latest transcript.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let recording = model.speech.phase == .recording
        func item(_ title: String, _ action: Selector?, key: String = "", modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            menu.addItem(item)
            return item
        }
        let title = item(recording ? "Recording…" : "Murmur", nil)
        title.isEnabled = false
        menu.addItem(.separator())
        _ = item(recording ? "Finish Recording" : "Record", #selector(toggleRecording), key: " ", modifiers: [.control, .option])
        let last = model.lastTranscript
        let busy = model.speech.phase.isBusy
        let copy = item("Copy Last Transcript", last == nil ? nil : #selector(copyLastTranscript))
        copy.toolTip = last?.title
        _ = item("Paste Last Transcript", last == nil || busy ? nil : #selector(pasteLastTranscript), key: "v", modifiers: [.control, .option])
        _ = item("Type Last Transcript", last == nil || busy ? nil : #selector(typeLastTranscript), key: "t", modifiers: [.control, .option])
        _ = item("Edit Selection by Voice", busy ? nil : #selector(editSelectionByVoice), key: "e", modifiers: [.control, .option])
        menu.addItem(.separator())
        _ = item(model.assistant.isListening ? "Send Question" : "Ask About Your Screen", #selector(askAboutScreen))
        _ = item("Commands…", #selector(openCommands), key: " ", modifiers: [.option])
        _ = item(model.meetings.liveID == nil ? "Take Meeting Notes" : "End Meeting and Write Notes", #selector(toggleMeeting))
        menu.addItem(.separator())
        if model.health.reading.level == .danger {
            _ = item("⚠︎ \(model.health.reading.title)…", #selector(openMacHealth))
            menu.addItem(.separator())
        }
        if let update = model.updates.available {
            _ = item("Update Available: Murmur \(update.version)…", #selector(openUpdate))
        }
        _ = item("Open Library", #selector(openLibrary))
        _ = item("Settings…", #selector(openSettings))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Murmur", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    private func makeMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu(); appItem.submenu = app
        let about = NSMenuItem(title: "About Murmur", action: #selector(showAbout), keyEquivalent: ""); about.target = self; app.addItem(about)
        let welcome = NSMenuItem(title: "Welcome Guide…", action: #selector(showWelcome), keyEquivalent: ""); welcome.target = self; app.addItem(welcome)
        app.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","); settings.target = self; app.addItem(settings)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Murmur", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Murmur", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: ""); main.addItem(fileItem)
        let file = NSMenu(title: "File"); fileItem.submenu = file
        let record = NSMenuItem(title: "Start / Finish Dictation", action: #selector(toggleRecording), keyEquivalent: "n"); record.target = self; file.addItem(record)
        let show = NSMenuItem(title: "Open Library", action: #selector(openLibrary), keyEquivalent: "l"); show.target = self; file.addItem(show)
        let importItem = NSMenuItem(title: "Import Audio…", action: #selector(importAudio), keyEquivalent: "i"); importItem.target = self; file.addItem(importItem)
        file.addItem(.separator()); file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = NSMenuItem(title: "Search Library", action: #selector(focusSearch), keyEquivalent: "f"); find.target = self; edit.addItem(find)
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: ""); main.addItem(windowItem)
        let windows = NSMenu(title: "Window"); windowItem.submenu = windows
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = main
    }

    @objc func openLibrary() { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
    @objc private func openSettings() { openLibrary(); model.showSettings = true }
    @objc private func openHome() { model.section = .home; openLibrary() }
    @objc private func openMacHealth() { model.section = .health; openLibrary() }
    @objc private func toggleRecording() { model.toggleRecording() }
    @objc private func openCommands() { showPalette() }
    @objc private func toggleMeeting() {
        if model.meetings.liveID == nil { model.meetings.start() } else { model.meetings.stop() }
    }
    @objc private func copyLastTranscript() { if let text = model.lastTranscript?.text { model.copy(text) } }
    @objc private func pasteLastTranscript() { model.pasteLastTranscript() }
    @objc private func importAudio() { openLibrary(); model.importAudio() }
    @objc private func focusSearch() { openLibrary(); NotificationCenter.default.post(name: .murmurSearch, object: nil) }
    @objc private func openUpdate() { if let url = model.updates.available?.url { NSWorkspace.shared.open(url) } }
    @objc private func typeLastTranscript() { model.typeLastTranscript() }
    @objc private func editSelectionByVoice() { model.toggleEditRecording() }
    @objc private func showWelcome() { openLibrary(); model.showSettings = false; model.showOnboarding = true }
    @objc private func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "Murmur", .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0", .credits: NSAttributedString(string: "A little less typing. A lot more you.\nNative dictation. On-device speech. Your own library.")])
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { openLibrary(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ducking?.restoreNow()
        model.assistant.shutDown()
        if model.speech.phase.isBusy || model.activeID != nil || model.commandListening || model.meetings.hasUnsavedAudio {
            Task { await model.prepareToQuit(); shortcut.unregister(); fnShortcut.stop(); commandChord.stop(); NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        model.meetings.saveForQuit()
        model.flushEdits(); model.microphoneCheck.stop(); model.speech.localSpeech.parakeet.stop()
        shortcut.unregister(); fnShortcut.stop(); commandChord.stop(); return .terminateNow
    }
}

@main
struct MurmurMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
        withExtendedLifetime(delegate) {}
    }
}
