import AppKit
import SwiftUI

// MARK: The pill at the top

/// The session's voice, at the top of the screen: your words as you say them,
/// what Murmur is doing, what it said, and End. When it needs your OK, the
/// question and the button are right here too.
struct AgentPill: View {
    @ObservedObject var session: AgentSession
    @ObservedObject var speech: DictationEngine
    static let snap = Animation.spring(response: 0.26, dampingFraction: 0.82)

    var body: some View {
        HStack(spacing: 10) {
            glyph.frame(width: 26, height: 18)
            Text(line)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(dim ? 0.5 : 0.95))
                .lineLimit(1).truncationMode(.head)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .contentTransition(.opacity)
            buttons
        }
        .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 5)
        .frame(height: 38)
        .background(Color.black.opacity(0.72), in: Capsule())
        .glassEffect(.regular, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
        .padding(10)
        .animation(Self.snap, value: line)
        .animation(Self.snap, value: session.approval)
        .environment(\.colorScheme, .dark)
    }

    private var dim: Bool { session.approval == nil && session.heard.isEmpty && !session.working && session.reply.isEmpty }

    private var line: String {
        if let approval = session.approval { return approval.question }
        if !session.heard.isEmpty { return session.heard }
        if case .failed(let message) = session.phase { return message }
        if session.working { return session.caption.isEmpty ? "Thinking" : session.caption }
        if !session.reply.isEmpty { return session.reply }
        return session.micOpen ? "Listening" : "Hold Space + ↓ to talk"
    }

    @ViewBuilder private var glyph: some View {
        if let mark = session.mark, !session.working, session.heard.isEmpty, session.approval == nil, !session.reply.isEmpty {
            // Done on the spot: what it did, as a symbol that lands with a little bounce.
            ZStack {
                Circle().fill(Color(hex: 0x3D8BFF)).frame(width: 18, height: 18)
                Image(systemName: mark).font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white)
            }
            .symbolEffect(.bounce, value: session.reply)
            .transition(.scale(scale: 0.5).combined(with: .opacity))
        } else if session.micOpen, !session.heard.isEmpty || !session.working {
            Waveform(level: speech.level, quiet: session.heard.isEmpty)
        } else if session.working {
            Spinner(size: 13)
        } else if session.approval != nil {
            Image(systemName: "hand.raised.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Companion.amber)
        } else {
            Image(systemName: "waveform").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
        }
    }

    @ViewBuilder private var buttons: some View {
        if let approval = session.approval {
            Button("Not now") { session.resolveApproval(false) }
                .buttonStyle(PillButton(prominent: false))
            Button(approval.button) { session.resolveApproval(true) }
                .buttonStyle(PillButton(prominent: true))
        } else {
            Button("End") { session.endSession() }
                .buttonStyle(PillButton(prominent: false))
        }
    }
}

struct PillButton: ButtonStyle {
    var prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? .black : .white.opacity(0.9))
            .padding(.horizontal, 11).frame(height: 27)
            .background(prominent ? Color.white : Color.white.opacity(configuration.isPressed ? 0.22 : 0.13), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .contentShape(Capsule())
    }
}

// MARK: The cards

/// The answers, building themselves along the top of the screen as Murmur works.
struct AgentShelf: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ForEach(session.cards) { card in
                AgentCardView(card: card, approve: { session.resolveApproval($0) })
                    .transition(.asymmetric(insertion: .scale(scale: 0.86, anchor: .topLeading).combined(with: .opacity),
                                            removal: .scale(scale: 0.94).combined(with: .opacity)))
            }
        }
        .padding(12)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: session.cards)
        .environment(\.colorScheme, .dark)
    }
}

struct AgentCardView: View {
    let card: AgentCard
    var approve: (Bool) -> Void = { _ in }
    static let width: CGFloat = 272

    /// A sent message folds down to one line.
    private var folded: Bool { card.kind == .draft && card.done }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            if !folded {
                content
                if let button = card.asking {
                    HStack(spacing: 6) {
                        Button("Not now") { approve(false) }.buttonStyle(PillButton(prominent: false))
                        Spacer()
                        Button(button) { approve(true) }.buttonStyle(PillButton(prominent: true))
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(card.asking != nil ? Companion.accent.opacity(0.7) : .white.opacity(0.1), lineWidth: card.asking != nil ? 1.2 : 0.8))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: card)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 9) {
            CardIcon(name: card.icon)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                if !card.subtitle.isEmpty {
                    Text(card.subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if card.done || !card.status.isEmpty {
                HStack(spacing: 3) {
                    if card.done { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                    Text(card.status.isEmpty ? "Done" : card.status).lineLimit(1)
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(card.done ? .white.opacity(0.75) : .white.opacity(0.5))
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch card.kind {
        case .stats: StatsRow(stats: card.stats)
        case .bars:
            if !card.stats.isEmpty { StatsRow(stats: card.stats) }
            BarChart(bars: card.bars).frame(height: 74)
        case .list: ItemList(items: card.items)
        case .progress:
            if !card.stats.isEmpty { StatsRow(stats: card.stats) }
            ItemList(items: card.items, progress: true)
        case .draft: DraftBody(card: card)
        case .note:
            if !card.stats.isEmpty { StatsRow(stats: card.stats) }
            if !card.body.isEmpty {
                Text(card.body).font(.system(size: 12)).foregroundStyle(.white.opacity(0.82)).lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !card.items.isEmpty { ItemList(items: card.items) }
        }
    }
}

/// The app a card came from, or a symbol.
struct CardIcon: View {
    let name: String
    var body: some View {
        Group {
            if let icon = Self.appIcon(name) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? "sparkles" : name)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .frame(width: 24, height: 24)
    }

    private static var cache: [String: NSImage] = [:]
    static func appIcon(_ name: String) -> NSImage? {
        guard !name.isEmpty, !name.contains(".") || name.hasSuffix(".app") else { return nil }
        if let cached = cache[name] { return cached }
        let app = name.hasSuffix(".app") ? name : name + ".app"
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"] {
            let path = folder + "/" + app
            if FileManager.default.fileExists(atPath: path) {
                let icon = NSWorkspace.shared.icon(forFile: path)
                cache[name] = icon
                return icon
            }
        }
        return nil
    }
}

private struct StatsRow: View {
    let stats: [AgentCard.Stat]
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                VStack(alignment: .leading, spacing: 2) {
                    Text(stat.value).font(.system(size: 21, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
                    Text(stat.label).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
        }
    }
}

private struct BarChart: View {
    let bars: [AgentCard.Bar]
    var body: some View {
        let top = max(bars.map(\.value).max() ?? 1, 0.0001)
        let marked = bars.contains { $0.highlight } ? nil : bars.indices.max { bars[$0].value < bars[$1].value }
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    let lit = bar.highlight || index == marked
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(lit ? Color.white : Color.white.opacity(0.2))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, 56 * bar.value / top))
                }
            }
            .frame(height: 56, alignment: .bottom)
            HStack {
                Text(bars.first?.label ?? "")
                Spacer()
                Text(bars.last?.label ?? "")
            }
            .font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.42)).lineLimit(1)
        }
    }
}

private struct ItemList: View {
    let items: [AgentCard.Item]
    var progress = false
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 8) {
                    mark(item.state)
                    Text(item.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                    Spacer(minLength: 6)
                    if progress, item.state == "working" {
                        Shimmer().frame(width: 46, height: 3)
                    } else if !item.detail.isEmpty {
                        Text(item.detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                }
            }
        }
    }

    @ViewBuilder private func mark(_ state: String) -> some View {
        switch state {
        case "done": Image(systemName: "checkmark.circle.fill").foregroundStyle(Companion.green)
        case "working": Spinner(size: 11)
        case "flag": Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Companion.amber)
        default: Circle().fill(Color.white.opacity(0.35)).frame(width: 5, height: 5).frame(width: 13)
        }
    }
}

private struct DraftBody: View {
    let card: AgentCard
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !card.to.isEmpty {
                HStack(spacing: 6) {
                    Text("To").foregroundStyle(.white.opacity(0.45))
                    Image(systemName: "person.crop.circle.fill").foregroundStyle(.white.opacity(0.55))
                    Text(card.to).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 8).frame(height: 24).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if !card.subject.isEmpty {
                Text(card.subject).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
            }
            Text(card.body).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.78)).lineLimit(7)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A job that's under way: a light running along a line.
private struct Shimmer: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.3) / 1.3
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(Color.white.opacity(0.85))
                        .frame(width: geometry.size.width * 0.35)
                        .offset(x: geometry.size.width * (CGFloat(t) * 1.35 - 0.35))
                }
                .clipShape(Capsule())
            }
        }
    }
}
