import AppKit
import Combine
import OSLog

/// Talk while you work. Space + ↓ opens a session: Murmur listens, your AI plan
/// works on your Mac with Murmur's tools, answers build themselves as cards, and
/// Murmur says a sentence back. Keep talking ("send it", "and log it in the
/// invoices sheet") until you press End or Esc. No chat window.
@MainActor
final class AgentSession: ObservableObject {
    enum Phase: Equatable {
        /// No session.
        case off
        /// The session is open, the microphone is closed: hold Space + ↓ to talk.
        case idle
        case listening
        case working
        case failed(String)
    }

    struct Approval: Equatable {
        let question: String
        let button: String
        let card: String?
    }

    @Published private(set) var phase: Phase = .off
    /// What you're saying right now.
    @Published private(set) var heard = ""
    /// What you said last, shown while Murmur works on it.
    @Published private(set) var request = ""
    /// Murmur's last sentence.
    @Published private(set) var reply = ""
    /// What it's doing right now ("Reading Numbers").
    @Published private(set) var activity = ""
    /// The pill's line while it works: what it's doing, or what it last said, whichever is newer.
    @Published private(set) var caption = ""
    @Published private(set) var cards: [AgentCard] = []
    @Published private(set) var approval: Approval?
    @Published private(set) var micOpen = false
    @Published private(set) var working = false
    /// Space + ↓ talks to the agent (on) or to the classic Ask (off).
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "agentEnabled"); if !enabled { endSession() } } }

    var isOn: Bool { phase != .off }

    let assistant: AssistantCenter
    let toolbox = AgentToolbox()

    // Wired by AppModel and AppDelegate.
    var startListening: (() async throws -> Void)?
    var finishListening: (() async throws -> String)?
    var cancelListening: (() async -> Void)?
    var liveTranscript: () -> String = { "" }
    var inputLevel: () -> Float = { 0 }
    var show: (() -> Void)?
    var hide: (() -> Void)?
    var playSound: ((String) -> Void)?
    var clearPointer: (() -> Void)?

    private let defaults: UserDefaults
    private var brain: AgentBrain?
    private var brainKey = ""
    private var listenTask: Task<Void, Never>?
    private var turnTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var approvalWaiter: CheckedContinuation<Bool, Never>?
    /// Space + ↓ is down: listening doesn't stop on a pause.
    private var held = false
    /// Space + ↓ came back up: send what was said.
    private var released = false
    private var subscriptions = Set<AnyCancellable>()
    private let log = Logger(subsystem: "app.murmur.mac", category: "Agent")

    private let makeBrain: (() -> AgentBrain)?

    init(assistant: AssistantCenter, defaults: UserDefaults, makeBrain: (() -> AgentBrain)? = nil) {
        self.assistant = assistant
        self.defaults = defaults
        self.makeBrain = makeBrain
        enabled = defaults.object(forKey: "agentEnabled") as? Bool ?? true
        toolbox.activity = { [weak self] text in self?.activity = text; self?.caption = text }
        toolbox.updateCard = { [weak self] id, arguments in self?.upsert(id, arguments) }
        toolbox.confirm = { [weak self] question, button, card in
            await self?.askApproval(question, button: button, card: card) ?? false
        }
    }

    // MARK: The key

    /// Space + ↓ went down: open a session, or talk in the one that's open.
    func begin() {
        guard enabled else { return }
        held = true; released = false
        if phase == .off { open() }
        idleTask?.cancel()
        // Talking over Murmur: it stops so it can hear you.
        if assistant.isSpeaking { assistant.stopSpeaking() }
        if listenTask == nil { listen() }
    }

    /// From the menu: open a session and listen, no key held.
    func start() {
        guard enabled else { return }
        held = false; released = false
        if phase == .off { open() }
        if listenTask == nil { listen() }
    }

    /// Testing only (Murmur started with --debug-requests): typed words, as if said in a session.
    func debugRun(_ text: String) {
        autoListen = false
        if phase == .off { open() }
        Task { await dispatch(text) }
    }
    private var autoListen = true

    /// Space + ↓ came back up: what you said goes now, without waiting for a pause.
    func end() {
        guard held else { return }
        held = false
        released = true
    }

    /// Esc: stop what's running; if nothing is, end the session.
    func cancel() {
        if working || approval != nil {
            resolveApproval(false)
            brain?.interrupt()
            turnTask?.cancel(); turnTask = nil
            working = false; activity = ""
            assistant.stopSpeaking()
            reply = "Stopped."
            phase = micOpen ? .listening : .idle
            clearPointer?()
            scheduleIdleEnd()
        } else { endSession() }
    }

    func endSession() {
        guard phase != .off else { return }
        resolveApproval(false)
        brain?.interrupt()
        brain?.newConversation()
        turnTask?.cancel(); turnTask = nil
        listenTask?.cancel(); listenTask = nil
        idleTask?.cancel(); idleTask = nil
        if micOpen { micOpen = false; Task { await cancelListening?() } }
        assistant.stopSpeaking()
        toolbox.reset()
        clearPointer?()
        held = false; released = false; working = false
        phase = .off
        hide?()
        // The cards fade with the panel, then go.
        Task { try? await Task.sleep(for: .milliseconds(400)); if phase == .off { cards = []; heard = ""; request = ""; reply = ""; activity = "" } }
    }

    /// Dictation wants the microphone: the session stops listening (it stays open).
    func yieldMicrophone() async {
        guard micOpen, !held else { return }
        listenTask?.cancel(); listenTask = nil
        micOpen = false
        await cancelListening?()
        if phase == .listening { phase = working ? .working : .idle }
    }

    var listeningOnItsOwn: Bool { micOpen && !held }

    private func open() {
        if !CommandLine.arguments.contains("--debug-requests") { autoListen = true }
        cards = []; heard = ""; request = ""; reply = ""; activity = ""; caption = ""
        approval = nil
        toolbox.reset()
        currentBrain().newConversation()
        phase = .listening
        show?()
        let brain = currentBrain()
        Task { await brain.warm() }
        if assistant.speaks, assistant.naturalVoice { assistant.natural.warm() }
    }

    private func currentBrain() -> AgentBrain {
        let key = "\(assistant.provider.rawValue)/\(assistant.model)"
        if let brain, key == brainKey { return brain }
        brain?.shutDown()
        let made: AgentBrain
        if let makeBrain { made = makeBrain() }
        else if assistant.provider == .chatgpt { made = CodexAgent(model: CodexAgent.model) }
        else { made = ClaudeAgent(model: assistant.claudeModel) }
        made.onTool = { [weak self] name, arguments in
            guard let self else { return AgentToolResult(text: "Murmur is closing.", ok: false) }
            return await self.toolbox.run(name, arguments)
        }
        made.onSay = { [weak self] text in self?.said(text) }
        brain = made; brainKey = key
        return made
    }

    // MARK: Listening

    /// Keeps the microphone open while the session is: each pause after you speak sends
    /// what you said. Murmur's own voice is never heard as you. After a while of
    /// silence the microphone closes; the session stays until End.
    private func listen() {
        listenTask = Task { [weak self] in
            await self?.listenLoop()
            self?.listenTask = nil
        }
    }

    private func listenLoop() async {
        var quietSince = Date()
        while !Task.isCancelled, phase != .off {
            // Let Murmur finish talking first, so the microphone doesn't hear it.
            while assistant.isSpeaking, !held, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled, phase != .off else { return }
            do {
                try await startListening?()
            } catch {
                micOpen = false
                if phase == .listening { phase = working ? .working : .idle }
                return
            }
            micOpen = true
            if !working { phase = .listening }
            let opened = Date()
            var lastText = "", changed = opened, loud = Date.distantPast, spoke = false
            var heardSelf = false
            while !Task.isCancelled, phase != .off {
                try? await Task.sleep(for: .milliseconds(120))
                let text = liveTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
                heard = text
                if inputLevel() > 0.5 { loud = Date() }
                if text != lastText { lastText = text; changed = Date() }
                if !text.isEmpty { spoke = true }
                // Murmur started talking while you hadn't: listen again once it's done.
                if !spoke, !held, assistant.isSpeaking { heardSelf = true; break }
                if released { break }
                if held { continue }
                // Done talking: the words stopped changing and the room went quiet. In a noisy room
                // (a fan, music) the words alone decide, a little later, instead of waiting out the 45 s.
                let still = Date().timeIntervalSince(changed), quiet = Date().timeIntervalSince(loud)
                if spoke, still > 1.0, quiet > 0.7 || still > 2.0 { break }
                if spoke, Date().timeIntervalSince(opened) > 45 { break }
                // Nothing said for a while, and nothing going on: close the microphone.
                if !spoke, !working, approval == nil, Date().timeIntervalSince(opened) > 20 { break }
            }
            let send = spoke || released
            released = false
            if Task.isCancelled || phase == .off { return }
            if heardSelf || !send {
                await cancelListening?()
                micOpen = false; heard = ""
                if heardSelf { continue }
                if !working, approval == nil, Date().timeIntervalSince(quietSince) > 15 {
                    if phase == .listening { phase = .idle }
                    scheduleIdleEnd()
                    return
                }
                continue
            }
            let words = ((try? await finishListening?()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            micOpen = false; heard = ""
            quietSince = Date()
            guard !words.isEmpty, phase != .off else { continue }
            await dispatch(words)
        }
    }

    // MARK: Turns

    /// What you said, as one message: an answer to a question it asked, more for the job it's on, or a new job.
    func dispatch(_ words: String) async {
        request = words
        RequestTrace.begin(words)
        if approval != nil {
            if Self.isYes(words) { resolveApproval(true); return }
            resolveApproval(false)
            if Self.isNo(words) { return }
        }
        if working, let brain {
            if await brain.steer("They added: \(words)") { return }
            brain.interrupt()
            turnTask?.cancel()
            await turnTask?.value
        }
        // "Open Spotify", "pause", "volume 30": done right away, no AI round trip.
        if !working, let commands = toolbox.commands, let quick = commands.instant(words) {
            RequestTrace.log("instant: \(quick.title)")
            let outcome = await commands.runInstant(quick, text: words)
            caption = outcome.text; reply = outcome.text
            if !outcome.ok { assistant.speak(Self.short(outcome.text)) }
            if phase != .off { phase = micOpen ? .listening : .idle }
            scheduleIdleEnd()
            return
        }
        startTurn(words)
    }

    private func startTurn(_ words: String) {
        let brain = currentBrain()
        idleTask?.cancel()
        working = true
        activity = "Thinking"; caption = "Thinking"; reply = ""
        if phase != .listening { phase = .working }
        let prompt = Self.prompt(words, screen: toolbox.glance())
        let started = Date()
        turnTask = Task { [weak self] in
            do {
                try await brain.send(prompt)
                RequestTrace.log("agent finished in \(RequestTrace.ms(since: started))")
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                RequestTrace.log("agent failed: \(error.localizedDescription)")
                self.reply = error.localizedDescription
                self.assistant.speak(Self.short(error.localizedDescription))
            }
            guard let self, !Task.isCancelled else { return }
            self.working = false
            self.activity = ""
            self.clearPointer?()
            if self.phase != .off { self.phase = self.micOpen ? .listening : .idle }
            // Ready for what's next: listen for a follow-up.
            if self.phase != .off, self.autoListen, self.listenTask == nil { self.listen() }
        }
    }

    /// What the model reads: what's in front, the time, and your words.
    static func prompt(_ words: String, screen: String? = nil) -> String {
        let front = AssistantCenter.frontContext()
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE d MMMM yyyy, h:mm a"
        var lines = ["Now: \(formatter.string(from: Date()))"]
        if !front.app.isEmpty { lines.append("In front: \(front.app)" + (front.window.isEmpty ? "" : " — “\(front.window)”")) }
        if let screen, !screen.isEmpty {
            lines.append("Screen now (numbers work with click and type until the next look):\n\(screen)")
        }
        lines.append("They said: \(words)")
        return lines.joined(separator: "\n")
    }

    private func said(_ text: String) {
        let spoken = Self.short(text)
        reply = spoken; caption = spoken
        RequestTrace.log("agent said: \(spoken)")
        assistant.speak(spoken)
    }

    /// One or two sentences: the rest belongs on a card.
    static func short(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var sentences: [String] = []
        clean.enumerateSubstrings(in: clean.startIndex..., options: .bySentences) { sentence, _, _, stop in
            if let sentence { sentences.append(sentence.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if sentences.count == 2 { stop = true }
        }
        let joined = sentences.joined(separator: " ")
        return joined.isEmpty ? String(clean.prefix(200)) : String(joined.prefix(240))
    }

    private func scheduleIdleEnd() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard let self, !Task.isCancelled, !self.working, self.approval == nil, !self.micOpen else { return }
            self.endSession()
        }
    }

    // MARK: Approvals

    private func askApproval(_ question: String, button: String, card: String?) async -> Bool {
        resolveApproval(false)
        approval = Approval(question: question, button: button, card: card)
        if let card, let index = cards.firstIndex(where: { $0.id == card }) { cards[index].asking = button }
        idleTask?.cancel()
        if autoListen, listenTask == nil { listen() }
        return await withCheckedContinuation { continuation in approvalWaiter = continuation }
    }

    /// Your answer: a click on the card or the pill, or yes or no out loud.
    func resolveApproval(_ yes: Bool) {
        if let card = approval?.card, let index = cards.firstIndex(where: { $0.id == card }) { cards[index].asking = nil }
        approval = nil
        let waiter = approvalWaiter
        approvalWaiter = nil
        waiter?.resume(returning: yes)
        if yes { playSound?("start") }
    }

    static func isYes(_ words: String) -> Bool {
        let plain = AssistantIntent.plain(words)
        guard !isNo(words) else { return false }
        return ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "do it", "go ahead", "send", "send it", "approve", "confirm",
                "sounds good", "please do", "go for it", "looks good", "perfect", "great", "correct", "that's right", "thats right"]
            .contains { plain == $0 || plain.hasPrefix($0 + " ") }
    }

    static func isNo(_ words: String) -> Bool {
        let plain = AssistantIntent.plain(words)
        return ["no", "nope", "don't", "dont", "don t", "do not", "not now", "cancel", "stop", "wait", "hold on", "never mind", "nevermind", "not yet"]
            .contains { plain == $0 || plain.hasPrefix($0 + " ") }
    }

    // MARK: Cards

    private func upsert(_ id: String, _ arguments: [String: Any]) {
        if let index = cards.firstIndex(where: { $0.id == id }) {
            cards[index].apply(arguments)
        } else {
            var card = AgentCard(id: id, kind: .note, title: id)
            card.apply(arguments)
            cards.append(card)
            // Four at a time: the oldest finished one makes room.
            if cards.count > 4, let old = cards.firstIndex(where: { $0.done }) ?? cards.indices.first { cards.remove(at: old) }
        }
    }

    /// For the screen renders: a session part-way through.
    func seed(phase: Phase, heard: String = "", request: String = "", reply: String = "", activity: String = "",
              cards: [AgentCard] = [], approval: Approval? = nil, working: Bool = false) {
        self.phase = phase; self.heard = heard; self.request = request; self.reply = reply; self.activity = activity
        self.caption = working ? (activity.isEmpty ? reply : activity) : reply
        self.cards = cards; self.approval = approval; self.working = working
    }
}
