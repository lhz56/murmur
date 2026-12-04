import AppKit
import AVFoundation
import SwiftUI

// MARK: The companion

/// Which side of the cursor the companion sits on. It flips near the screen's edges.
@MainActor
final class CompanionPlacement: ObservableObject {
    @Published var right = true
    @Published var below = true

    var alignment: Alignment {
        switch (right, below) {
        case (true, true): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }
    var anchor: UnitPoint {
        switch (right, below) {
        case (true, true): return .topLeading
        case (false, true): return .topTrailing
        case (true, false): return .bottomLeading
        case (false, false): return .bottomTrailing
        }
    }
}

/// Murmur rides next to your cursor while you ask: a waveform while it listens,
/// a spinner while it works, each step ticking off the moment it's done, and the
/// answer in a small bubble. Click-through, and it never takes focus.
struct AssistantBubble: View {
    @ObservedObject var center: AssistantCenter
    @ObservedObject var speech: DictationEngine
    @ObservedObject var placement: CompanionPlacement
    /// The window it lives in; the card itself hugs its content in one corner.
    static let size = CGSize(width: 400, height: 380)
    static let snap = Animation.spring(response: 0.24, dampingFraction: 0.8)

    @MainActor init(center: AssistantCenter, speech: DictationEngine, placement: CompanionPlacement? = nil) {
        self.center = center; self.speech = speech; self.placement = placement ?? CompanionPlacement()
    }

    private enum Mode: Equatable { case hidden, listening, working, steps, answer, waiting, failed(String) }

    private var mode: Mode {
        switch center.phase {
        case .idle: return .hidden
        case .failed(let message): return .failed(message)
        case .listening: return .listening
        case .waiting: return .waiting
        case .thinking where center.ranLocally && !center.plannedSteps.isEmpty: return .steps
        case .done where center.ranLocally && !center.plannedSteps.isEmpty && center.answer.isEmpty: return .steps
        case .thinking: return .working
        case .answering, .done: return center.answer.isEmpty && center.outcomes.isEmpty ? .working : .answer
        }
    }

    var body: some View {
        ZStack(alignment: placement.alignment) {
            Color.clear
            if mode != .hidden {
                card.transition(.asymmetric(insertion: .scale(scale: 0.5, anchor: placement.anchor).combined(with: .opacity),
                                            removal: .opacity))
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .animation(Self.snap, value: mode == .hidden)
        .environment(\.colorScheme, .dark)
    }

    private var card: some View {
        Hug(maxWidth: 340) {
            content
                .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(.white.opacity(0.11), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
        .animation(Self.snap, value: mode)
        .animation(Self.snap, value: center.stepAt)
        .animation(.easeOut(duration: 0.14), value: center.answer)
        .animation(.easeOut(duration: 0.12), value: liveLine)
        .padding(4)
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .hidden: EmptyView()
        case .listening:
            HStack(spacing: 9) {
                Waveform(level: center.isListening ? speech.level : 0, quiet: center.autoListening && speech.liveText.isEmpty)
                Text(liveLine.isEmpty ? listeningLabel : liveLine)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(liveLine.isEmpty ? 0.55 : 0.94))
                    .lineLimit(1).truncationMode(.head)
            }
        case .working:
            HStack(spacing: 9) {
                Spinner()
                Text(center.walkStep > 0 ? "Checking the screen" : center.sawScreen ? "Looking at your screen" : "Thinking")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7))
            }
        case .steps:
            StepList(steps: center.plannedSteps, at: center.stepAt, gate: center.gateIndex, runsAt: center.runsAt,
                     finished: center.phase == .done, problem: center.outcomes.first?.problem)
        case .answer:
            VStack(alignment: .leading, spacing: 7) {
                if center.walkStep > 0 {
                    Text("Step \(center.walkStep + (center.phase.isWorking ? 1 : 0))")
                        .font(.system(size: 10.5, weight: .bold)).foregroundStyle(Companion.accent)
                        .contentTransition(.numericText())
                }
                if !center.answer.isEmpty {
                    Text(center.answer).font(.system(size: 13.5)).foregroundStyle(.white).lineSpacing(2.5)
                        .lineLimit(10).truncationMode(.head)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(center.outcomes) { outcome in
                    HStack(spacing: 7) {
                        StepGlyph(state: outcome.problem == nil ? .done : .failed)
                        Text(outcome.problem ?? outcome.title).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                    }
                }
            }
        case .waiting:
            HStack(spacing: 9) {
                Image(systemName: "cursorarrow.click.2").font(.system(size: 13, weight: .semibold)).foregroundStyle(Companion.gradient)
                Text("Your turn · click it").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            }
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: 13)).foregroundStyle(Companion.amber)
                Text(message).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.9)).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var liveLine: String {
        guard center.isListening else { return "" }
        return String(speech.liveText.trimmingCharacters(in: .whitespacesAndNewlines).suffix(140))
    }

    private var listeningLabel: String {
        if center.autoListening { return center.walkStep > 0 ? "Click it, or ask me something" : "Still listening" }
        return "Listening"
    }
}

enum Companion {
    static let accent = Color(hex: 0xA99BFF)
    static let amber = Color(hex: 0xF2B35B)
    static let green = Color(hex: 0x30D158)
    static let gradient = LinearGradient(colors: [Color(hex: 0xC4B5FF), Color(hex: 0x7C6CFF), Color(hex: 0x4F8BFF)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The plan as a checklist: each step ticks off the moment it's done.
private struct StepList: View {
    let steps: [String]
    let at: Int
    let gate: Int?
    let runsAt: Date?
    let finished: Bool
    let problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                let state = state(index)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        StepGlyph(state: state)
                        Text(step).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(state == .pending ? 0.42 : state == .done ? 0.72 : 0.96))
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                    if state == .failed, let problem {
                        Text(problem).font(.system(size: 11.5)).foregroundStyle(Companion.amber)
                            .fixedSize(horizontal: false, vertical: true).padding(.leading, 23)
                    }
                }
            }
            if runsAt != nil {
                Text("esc to stop").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.38))
                    .padding(.leading, 23).transition(.opacity)
            }
        }
    }

    private func state(_ index: Int) -> StepGlyph.State {
        if finished {
            if problem == nil { return .done }
            return index < at ? .done : index == at ? .failed : .pending
        }
        if index < at { return .done }
        if let runsAt, index == gate { return .countdown(runsAt) }
        return index == at ? .running : .pending
    }
}

/// One step's status: a dot, a spinner, the countdown before a click or typing, a tick, or a warning.
struct StepGlyph: View {
    enum State: Equatable { case pending, running, countdown(Date), done, failed }
    let state: State

    var body: some View {
        ZStack {
            switch state {
            case .pending:
                Circle().strokeBorder(.white.opacity(0.28), lineWidth: 1.4).frame(width: 9, height: 9)
            case .running:
                Spinner(size: 13)
            case .countdown(let runsAt):
                TimelineView(.animation) { context in
                    let left = max(0, runsAt.timeIntervalSince(context.date)) / AssistantCenter.previewTime
                    ZStack {
                        Circle().stroke(.white.opacity(0.14), lineWidth: 2)
                        Circle().trim(from: 0, to: 1 - left).stroke(Companion.gradient, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 12, height: 12)
                }
            case .done:
                Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 15, height: 15).background(Companion.green, in: Circle())
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            case .failed:
                Image(systemName: "exclamationmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.black.opacity(0.8))
                    .frame(width: 15, height: 15).background(Companion.amber, in: Circle())
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

/// A small arc that spins.
struct Spinner: View {
    var size: CGFloat = 14
    var body: some View {
        TimelineView(.animation) { context in
            Circle().trim(from: 0.08, to: 0.78)
                .stroke(AngularGradient(colors: [Color(hex: 0x7C6CFF).opacity(0.1), Color(hex: 0xC4B5FF)], center: .center),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees((context.date.timeIntervalSinceReferenceDate * 1.3).truncatingRemainder(dividingBy: 1) * 360))
                .frame(width: size, height: size)
        }
        .frame(width: 15, height: 15)
        .accessibilityHidden(true)
    }
}

/// Five bars that move with your voice, and breathe a little when you're quiet.
struct Waveform: View {
    let level: Float
    var quiet = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<5, id: \.self) { bar in
                    Capsule().fill(Companion.gradient)
                        .frame(width: 3, height: height(bar, t))
                }
            }
            .frame(width: 25, height: 18)
        }
        .opacity(quiet ? 0.55 : 1)
        .animation(.linear(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }

    private func height(_ bar: Int, _ t: TimeInterval) -> CGFloat {
        let shape: [CGFloat] = [0.55, 0.85, 1, 0.8, 0.6]
        let idle = (sin(t * 3.6 + Double(bar) * 0.8) + 1) / 2 * 2.5
        let voice = CGFloat(min(max(level, 0) * 1.6, 1)) * 13 * shape[bar] * CGFloat(0.75 + 0.25 * sin(t * 11 + Double(bar) * 1.7))
        return 4 + CGFloat(idle) + voice
    }
}

/// Sizes its content to its natural width, up to `maxWidth`, wrapping past that,
/// so a one-line state is a small pill and a long answer is a tidy bubble.
struct Hug: Layout {
    var maxWidth: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(.unspecified)
        let width = min(ideal.width, maxWidth, proposal.width ?? .infinity)
        return view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// Lays chips out in rows, wrapping as needed.
struct FlowRow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing; row = max(row, size.height)
        }
        return CGSize(width: width == .infinity ? x : width, height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing; row = max(row, size.height)
        }
    }
}

// MARK: Pointing

/// Murmur's companion pointer: a small glowing triangle that sits by your mouse
/// while a session is on, glides off to point at what Murmur means or is about to
/// press, says what it is in a small bubble, and comes back. Your own mouse is
/// never moved for it. Every frame is worked out from the clock, and it lives in
/// click-through windows, so it's smooth and never in your way.
@MainActor
final class PointerOverlay: ObservableObject {
    struct Mark: Identifiable, Equatable {
        let id = UUID()
        let point: CGPoint
        let label: String
        /// When the pointer gets there.
        let lands: TimeInterval
    }
    /// One flight, in global AppKit coordinates (y up). Points are where the tip goes.
    struct Leg: Equatable {
        let from: CGPoint, to: CGPoint, start: TimeInterval, duration: TimeInterval
        var end: TimeInterval { start + duration }
    }
    struct Press: Equatable { let point: CGPoint; let at: TimeInterval; let ok: Bool }

    @Published private(set) var marks: [Mark] = []
    @Published private(set) var legs: [Leg] = []
    @Published private(set) var presses: [Press] = []
    @Published private(set) var clearedAt: TimeInterval?
    /// On for a whole session: the pointer keeps you company by the mouse.
    @Published private(set) var companion = false
    /// Murmur is working: the pointer breathes.
    @Published var busy = false
    private var panels: [NSPanel] = []
    private var hideTask: Task<Void, Never>?

    /// Following the mouse: where the tip is now (smoothed), and when that was worked out.
    private var resting: CGPoint?
    private var restedAt: TimeInterval = 0
    /// For the frame renderer: a fixed mouse position instead of the real one.
    var mouseOverride: CGPoint?

    nonisolated static var now: TimeInterval { CACurrentMediaTime() }
    /// How long it stays on one thing before hopping to the next.
    static let dwell: TimeInterval = 0.42
    /// Where it sits by the mouse: a little below and to the right, pointing back at it.
    static let besideMouse = CGVector(dx: 13, dy: -15)

    /// Off for the frame renderer, which draws without any windows.
    var onScreen = true

    var mouse: CGPoint { mouseOverride ?? NSEvent.mouseLocation }
    var home: CGPoint { CGPoint(x: mouse.x + Self.besideMouse.dx, y: mouse.y + Self.besideMouse.dy) }

    func setCompanion(_ on: Bool, now: TimeInterval = PointerOverlay.now) {
        guard on != companion else { return }
        companion = on
        resting = nil
        if on {
            hideTask?.cancel()
            restedAt = now
            bringForward()
        } else if marks.isEmpty, presses.isEmpty {
            hidePanels()
        }
    }

    func show(_ points: [(CGPoint, String)], now: TimeInterval = PointerOverlay.now, from mouse: CGPoint? = nil) {
        if clearedAt != nil { reset() }
        let new = points.dropFirst(marks.count)
        guard !new.isEmpty else { return }
        hideTask?.cancel()
        let flying = legs.last.map { now < $0.end } ?? false
        var from = flying ? legs.last!.to : (mouse ?? spot(at: now))
        var start = flying ? legs.last!.end + Self.dwell : now
        if !flying, !marks.isEmpty, let last = legs.last { start = max(now, last.end + Self.dwell) }
        for (point, label) in new {
            let to = Self.aside(point)
            let duration = Self.flightTime(from, to)
            legs.append(Leg(from: from, to: to, start: start, duration: duration))
            marks.append(Mark(point: point, label: label, lands: start + duration * 0.7))
            from = to; start += duration + Self.dwell
        }
        resting = nil
        bringForward()
    }

    /// Murmur pressed something (or refused to): show it right where it happened.
    func press(at point: CGPoint, ok: Bool, now: TimeInterval = PointerOverlay.now) {
        guard clearedAt == nil else { return }
        presses.removeAll { now - $0.at > 1 }
        presses.append(Press(point: point, at: now, ok: ok))
        bringForward()
    }

    func clear(now: TimeInterval = PointerOverlay.now) {
        guard !marks.isEmpty || !presses.isEmpty, clearedAt == nil else { return }
        if companion {
            // Glide back to the mouse; the bubble and highlight fade on the way.
            let here = spot(at: now)
            clearedAt = now
            hideTask?.cancel()
            hideTask = Task {
                try? await Task.sleep(for: .milliseconds(240))
                guard !Task.isCancelled, clearedAt == now else { return }
                marks = []; presses = []; clearedAt = nil
                legs = [Leg(from: here, to: home, start: Self.now, duration: Self.flightTime(here, home))]
                resting = nil
            }
            if !onScreen {   // the renderer drives time itself
                hideTask?.cancel()
                marks = []; presses = []; clearedAt = nil
                legs = [Leg(from: here, to: home, start: now, duration: Self.flightTime(here, home))]
                resting = nil
            }
            return
        }
        clearedAt = now
        guard onScreen else { return }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            reset()
            if !companion { hidePanels() }
        }
    }

    func reset() { marks = []; legs = []; presses = []; clearedAt = nil; resting = nil }

    /// Point at one new thing, straight from wherever the pointer is now (no trip home in between).
    func point(at point: CGPoint, _ label: String, now: TimeInterval = PointerOverlay.now) {
        let here = spot(at: now)
        hideTask?.cancel()
        marks = []; legs = []; clearedAt = nil
        show([(point, label)], now: now, from: here)
    }

    private func bringForward() {
        guard onScreen else { return }
        makePanels()
        for panel in panels { panel.orderFrontRegardless() }
    }

    private func hidePanels() { for panel in panels { panel.orderOut(nil) } }

    /// The tip stops just below-right of the spot, pointing at it, so the thing itself stays visible.
    static func aside(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + 9, y: point.y - 9) }

    /// Short hops are quick; long ones take a little longer, never sluggish.
    static func flightTime(_ a: CGPoint, _ b: CGPoint) -> TimeInterval {
        min(0.55, max(0.26, 0.2 + hypot(b.x - a.x, b.y - a.y) / 4200))
    }

    var isVisible: Bool { companion || !legs.isEmpty || !presses.isEmpty }

    /// Where the tip is at time `t` (global coordinates), or nil when there's nothing to show.
    func spot(at t: TimeInterval) -> CGPoint {
        if let leg = legs.first(where: { t < $0.end }) {
            return t < leg.start ? leg.from : Self.position(leg, t)
        }
        if !marks.isEmpty, clearedAt == nil || !companion, let last = legs.last { return last.to }
        guard companion else { return legs.last?.to ?? home }
        // By the mouse: follow it with a little lag, so it feels attached but alive.
        let target = home
        let start = resting ?? legs.last?.to ?? target
        let dt = max(0, min(0.1, t - restedAt))
        let k = 1 - exp(-dt * 16)
        let next = CGPoint(x: start.x + (target.x - start.x) * k, y: start.y + (target.y - start.y) * k)
        resting = next; restedAt = t
        return next
    }

    /// Kept for callers that only care while it's pointing.
    func cursor(at t: TimeInterval) -> CGPoint? { legs.isEmpty && !companion ? nil : spot(at: t) }

    /// A gentle arc that leaves quickly and settles without wobble.
    static func position(_ leg: Leg, _ t: TimeInterval) -> CGPoint {
        let p = Motion.clamp((t - leg.start) / leg.duration)
        let e = Motion.settle(p, 6.5)
        let dx = leg.to.x - leg.from.x, dy = leg.to.y - leg.from.y, length = max(1, hypot(dx, dy))
        var nx = -dy / length, ny = dx / length
        if ny < 0 { nx = -nx; ny = -ny }                       // always bows upward
        let bend = min(90, length * 0.12)
        let c = CGPoint(x: (leg.from.x + leg.to.x) / 2 + nx * bend, y: (leg.from.y + leg.to.y) / 2 + ny * bend)
        let u = 1 - e
        return CGPoint(x: u * u * leg.from.x + 2 * u * e * c.x + e * e * leg.to.x,
                       y: u * u * leg.from.y + 2 * u * e * c.y + e * e * leg.to.y)
    }

    private func makePanels() {
        let frames = NSScreen.screens.map(\.frame)
        if panels.map(\.frame) == frames { return }
        for panel in panels { panel.orderOut(nil) }
        panels = frames.map { frame in
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = false
            panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false
            panel.contentView = NSHostingView(rootView: PointerScreen(overlay: self, frame: frame))
            panel.setFrame(frame, display: false)
            return panel
        }
    }
}

/// Small motion helpers, all pure functions of time.
enum Motion {
    static func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(b, max(a, x)) }
    /// Critically damped step, normalised to land exactly on 1.
    static func settle(_ p: Double, _ w: Double = 7.5) -> Double {
        guard p < 1 else { return 1 }
        return (1 - (1 + w * p) * exp(-w * p)) / (1 - (1 + w) * exp(-w))
    }
    /// Spring step response `dt` seconds after an event (0 → 1, may overshoot a little).
    static func spring(_ dt: Double, _ w: Double = 18, _ z: Double = 0.55) -> Double {
        guard dt > 0 else { return 0 }
        let wd = w * sqrt(1 - z * z)
        return 1 - exp(-z * w * dt) * (cos(wd * dt) + z / sqrt(1 - z * z) * sin(wd * dt))
    }
    static func easeOut(_ p: Double) -> Double { let q = clamp(p); return 1 - pow(1 - q, 3) }
}

private let pointerBlue = Color(hex: 0x3D8BFF)
private let pointerAmber = Color(hex: 0xF2B35B)

private struct PointerScreen: View {
    @ObservedObject var overlay: PointerOverlay
    let frame: CGRect

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !overlay.isVisible)) { _ in
            PointerFrame(overlay: overlay, frame: frame, t: PointerOverlay.now)
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// One frame of the overlay on one screen.
struct PointerFrame: View {
    let overlay: PointerOverlay
    let frame: CGRect
    let t: TimeInterval

    private func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y) }
    private var fade: Double { overlay.clearedAt.map { 1 - Motion.easeOut((t - $0) / 0.22) } ?? 1 }

    var body: some View {
        let tip = overlay.spot(at: t)
        let shown = (overlay.companion || !overlay.legs.isEmpty) && frame.insetBy(dx: -30, dy: -30).contains(tip)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for mark in overlay.marks where t >= mark.lands { drawFocus(&context, mark) }
                for press in overlay.presses where t >= press.at { drawRipple(&context, press) }
            }
            .opacity(fade)
            if shown { pointer(tip) }
        }
    }

    // MARK: Pointer

    private func pointer(_ tip: CGPoint) -> some View {
        let before = overlay.legs.isEmpty ? tip : (overlay.legs.first { t - 1.0 / 60 < $0.end }.map { PointerOverlay.position($0, max($0.start, t - 1.0 / 60)) } ?? tip)
        let vx = (tip.x - before.x) * 60, vy = (before.y - tip.y) * 60   // screen space, y down
        let speed = hypot(vx, vy)
        // In flight the tip leads; at rest it points up-left, like a cursor.
        var turn = 0.0
        if speed > 80 {
            let heading = atan2(vy, vx) * 180 / .pi
            turn = ((heading + 135) + 540).truncatingRemainder(dividingBy: 360) - 180
            turn *= Motion.clamp((speed - 80) / 900)
        }
        // A press: a quick squeeze. Refused: a little shake, in amber.
        let press = overlay.presses.last { t >= $0.at && t - $0.at < 0.6 }
        let age = press.map { t - $0.at } ?? 9
        let squeeze = press?.ok == true ? (age < 0.07 ? age / 0.07 : max(0, 1 - Motion.spring(age - 0.07, 22, 0.6))) : 0
        let refused = press.map { !$0.ok } ?? false
        let shake = refused ? sin(age * 44) * 5 * exp(-age * 6) : 0
        let breath = overlay.busy ? 0.5 + 0.5 * sin(t * 2 * .pi / 1.4) : 0
        let first = min(overlay.legs.first?.start ?? t, t)
        let appear = overlay.companion && overlay.legs.isEmpty ? 1 : Motion.spring(t - first, 20, 0.7)
        let scale: Double = (1 - 0.18 * squeeze) * (0.6 + 0.4 * appear) * (1 + 0.05 * breath)
        let glow: Double = 0.55 + 0.35 * breath
        let spot = local(tip)
        let x: Double = spot.x + 130 + shake, y: Double = spot.y + 30
        return ZStack(alignment: .topLeading) {
            PointerTriangle(tint: refused ? pointerAmber : pointerBlue, glow: glow)
                .scaleEffect(scale, anchor: .topLeading)
                .rotationEffect(.degrees(turn), anchor: .topLeading)
            bubble
        }
        .frame(width: 260, height: 60, alignment: .topLeading)
        .position(x: x, y: y)
    }

    @ViewBuilder private var bubble: some View {
        if let (text, since) = currentLabel() {
            let pop: Double = Motion.spring(since, 20, 0.7)
            let shown: Double = Motion.clamp(since / 0.12) * fade
            PointerBubble(text: text)
                .scaleEffect(0.85 + 0.15 * pop, anchor: .topLeading)
                .opacity(shown)
                .offset(x: 20, y: 17)
        }
    }

    /// The bubble: what it's pointing at, once it gets there.
    private func currentLabel() -> (String, Double)? {
        guard let mark = overlay.marks.last(where: { t >= $0.lands }) else { return nil }
        // Gone while it hops to the next one.
        if let next = overlay.marks.first(where: { $0.lands > mark.lands }), t >= next.lands - 0.4 { return nil }
        let number = overlay.marks.count > 1 ? overlay.marks.firstIndex(of: mark).map { "\($0 + 1)" } : nil
        let text = [number, mark.label.isEmpty ? nil : mark.label].compactMap { $0 }.joined(separator: " · ")
        return text.isEmpty ? nil : (text, t - mark.lands)
    }

    // MARK: Canvas

    /// A soft spot on the thing it means.
    private func drawFocus(_ context: inout GraphicsContext, _ mark: PointerOverlay.Mark) {
        let dt = t - mark.lands
        let grow = Motion.spring(dt, 18, 0.8)
        let r = 15 + 3 * grow
        let c = local(mark.point)
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        context.fill(Path(ellipseIn: rect), with: .color(pointerBlue.opacity(0.14 * grow)))
        context.stroke(Path(ellipseIn: rect), with: .color(pointerBlue.opacity(0.55 * grow)), lineWidth: 1.5)
    }

    /// One ripple where it pressed.
    private func drawRipple(_ context: inout GraphicsContext, _ press: PointerOverlay.Press) {
        let q = (t - press.at) / 0.45
        guard q > 0, q < 1 else { return }
        let c = local(press.point)
        let r = 12 + 22 * Motion.easeOut(q)
        context.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                       with: .color((press.ok ? pointerBlue : pointerAmber).opacity(0.7 * (1 - q))), lineWidth: 2 * (1 - q) + 0.5)
    }
}

/// What the pointer is pointing at, in a small dark bubble beside it.
struct PointerBubble: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 9).frame(height: 24)
            .background(Color(hex: 0x141821).opacity(0.92), in: Capsule())
            .overlay(Capsule().stroke(pointerBlue.opacity(0.55), lineWidth: 1))
            .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
            .fixedSize()
    }
}

/// The pointer itself: a small rounded triangle, tip at the top-left corner of its frame.
struct PointerTriangle: View {
    var tint: Color = pointerBlue
    var glow: Double = 0.6

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedTriangle().fill(tint.opacity(min(1, glow + 0.2))).blur(radius: 7).scaleEffect(1.15)
            RoundedTriangle().fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.35), tint],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            RoundedTriangle().stroke(.white.opacity(0.9), lineWidth: 1.2)
        }
        .frame(width: 21, height: 21)
        .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
    }
}

/// A rounded arrowhead pointing up-left; the tip is at the frame's top-left corner.
struct RoundedTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        let tip = CGPoint(x: rect.minX + 0.5, y: rect.minY + 0.5)
        let right = CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.42)
        let bottom = CGPoint(x: rect.minX + rect.width * 0.42, y: rect.maxY)
        var path = Path()
        path.move(to: CGPoint(x: (tip.x + right.x) / 2, y: (tip.y + right.y) / 2))
        path.addArc(tangent1End: right, tangent2End: bottom, radius: 3)
        path.addArc(tangent1End: bottom, tangent2End: tip, radius: 3)
        path.addArc(tangent1End: tip, tangent2End: right, radius: 1)
        path.closeSubpath()
        return path
    }
}

// MARK: Settings

/// Settings → Ask → Voice: Murmur's natural voice, or the Mac's own.
struct VoiceSettings: View {
    @ObservedObject var center: AssistantCenter
    @ObservedObject var natural: NaturalVoice
    private let macVoices = AssistantCenter.voices()

    var body: some View {
        Section("Voice") {
            Picker("Voice", selection: $center.naturalVoice) {
                Text("Murmur’s natural voice").tag(true)
                Text("Mac system voice").tag(false)
            }.pickerStyle(.radioGroup)
            if center.naturalVoice {
                natural.isAvailable ? AnyView(naturalRows) : AnyView(Text("This build doesn’t include the voice helper. Run Tools/BuildLocalSpeech.sh, then build again.")
                    .font(.system(size: 12)).foregroundStyle(Palette.muted))
            } else {
                Picker("Mac voice", selection: $center.voiceID) {
                    Text("Best available").tag("")
                    ForEach(macVoices, id: \.identifier) { voice in
                        Text(voice.name + (voice.quality == .premium ? " (Premium)" : voice.quality == .enhanced ? " (Enhanced)" : "")).tag(voice.identifier)
                    }
                }
                LabeledContent {
                    Button("Listen") { center.preview(voice: center.voiceID) }
                } label: {
                    Text("Sounds robotic?")
                    Text("Switch to Murmur’s natural voice above, or download a Premium voice in System Settings → Accessibility → Spoken Content.")
                }
            }
        }
    }

    @ViewBuilder private var naturalRows: some View {
        switch natural.state {
        case .notInstalled, .failed:
            LabeledContent {
                Button("Download") { natural.install() }
            } label: {
                Text("Download the voice")
                Text(failure ?? "A one-time download of about 400 MB. It runs on this Mac: nothing you hear is made online.")
            }
        case .installing(let fraction):
            LabeledContent {
                ProgressView(value: fraction).frame(width: 140)
            } label: {
                Text("Downloading the voice…")
                Text("\(Int(fraction * 100))% · you can keep using Murmur")
            }
        case .starting, .ready:
            Picker("Speaker", selection: $center.naturalVoiceID) {
                ForEach(NaturalVoice.choices) { choice in
                    Text("\(choice.name) · \(choice.note)").tag(choice.id)
                }
            }
            LabeledContent {
                Button(natural.isSpeaking ? "Stop" : "Listen") {
                    if natural.isSpeaking { natural.stop() } else { natural.warm(); center.previewNatural(center.naturalVoiceID) }
                }
            } label: {
                Text("Hear it")
                Text(natural.state == .ready ? "Made on this Mac in a fraction of a second." : "The first sentence takes a moment while the voice loads.")
            }
        }
    }

    private var failure: String? { if case .failed(let message) = natural.state { return message }; return nil }
}

/// Settings → Ask: who answers, which model, and the voice.
/// Talk while you work, on or off.
private struct AgentToggle: View {
    @ObservedObject var agent: AgentSession
    var body: some View {
        Toggle(isOn: $agent.enabled) {
            Text("Talk while you work")
            Text("Space + ↓ opens a session: your plan does the work on your Mac (opens apps, reads the screen, clicks, types, works in Numbers, Mail and Notes), answers appear as cards, and you keep talking until you press End. Anything that sends, buys or deletes waits for your OK. Off: one question at a time, as before.")
        }
    }
}

struct AssistantSettings: View {
    @ObservedObject var center: AssistantCenter
    var agent: AgentSession?
    @State private var status: AssistantStatus?
    @State private var screenAllowed = ScreenGrab.allowed
    private let voices = AssistantCenter.voices()

    var body: some View {
        Group { sections }
            .task(id: center.provider) { status = nil; status = await AssistantStatus.check(center.provider) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                screenAllowed = ScreenGrab.allowed
            }
    }

    @ViewBuilder private var sections: some View {
        Section {
            Toggle(isOn: $center.enabled) {
                Text("Ask about your screen")
                Text("Hold Space + ↓ and talk: ask about your screen, or tell it what to do (“open Slack, go to general and type I’m in”). Things it can do itself happen instantly; questions go to your ChatGPT or Claude plan.")
            }
            if let agent { AgentToggle(agent: agent).disabled(!center.enabled) }
        } footer: {
            Text("When you ask, that one screenshot and your words go to \(center.provider == .chatgpt ? "OpenAI" : "Anthropic") through your own \(center.provider.rawValue) plan. Your voice is turned into words on this Mac, and nothing is sent at any other time.")
                .font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
        }
        Section("Who answers") {
            Picker("Service", selection: $center.provider) {
                ForEach(AssistantProvider.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("Model", selection: Binding(get: { center.model }, set: { center.model = $0 })) {
                ForEach(center.provider.models) { choice in
                    VStack(alignment: .leading) {
                        Text(choice.name)
                        Text(choice.note).font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }.tag(choice.id)
                }
            }.pickerStyle(.radioGroup)
            LabeledContent {
                Button("Check again") { Task { status = nil; status = await AssistantStatus.check(center.provider) } }
            } label: {
                if let status {
                    Label {
                        Text(status.title)
                        Text(status.detail)
                    } icon: {
                        Image(systemName: status.ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(status.ready ? Palette.green : Palette.star)
                    }
                } else {
                    Text("Checking \(center.provider.appName)…")
                }
            }
        }
        Section("Seeing and speaking") {
            LabeledContent {
                if screenAllowed { Text("Allowed").foregroundStyle(Palette.green) }
                else { Button("Allow…") { ScreenGrab.requestAccess() } }
            } label: {
                Text("Screen Recording")
                Text(screenAllowed ? "Murmur captures the display under your pointer when you ask, and deletes it after the answer."
                                   : "Needed to see your screen. Without it, Ask still answers, without looking.")
            }
            Toggle("Speak answers", isOn: $center.speaks)
            Toggle(isOn: $center.keepsListening) {
                Text("Keep listening after answers")
                Text("Listens a few more seconds so you can just keep talking. Stay quiet and it closes.")
            }
            Toggle(isOn: $center.clicks) {
                Text("Let Ask click for you")
                Text("Name it when you ask (“turn on Wi-Fi”, “click Save”). It never clicks Send, Buy, Delete or anything like them.")
            }
        }
        if center.speaks { VoiceSettings(center: center, natural: center.natural) }
        if !center.recent.isEmpty {
            Section {
                LabeledContent("\(center.recent.count) recent question\(center.recent.count == 1 ? "" : "s")") {
                    Button("Clear") { center.clearRecent() }
                }
            } footer: {
                Text("Recent questions and answers are kept on this Mac, on the Home page.").font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
    }
}
