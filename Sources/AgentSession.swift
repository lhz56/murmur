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
    /// The symbol for something done on the spot ("arrow.down" after a scroll), shown in the pill.
    @Published private(set) var mark: String?
    @Published private(set) var working = false
    /// Space + ↓ talks to the agent (on) or to the classic Ask (off).
    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "agentEnabled"); if !enabled { endSession() } } }

    var isOn: Bool { phase != .off }

    let assistant: AssistantCenter
    let toolbox = AgentToolbox()
    /// Scrolling, tabs, shortcuts, clicking by name and by number: done here, no AI.
    let quick = QuickRunner()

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
    /// Each request and how it went, for the Commands history.
    var record: ((_ said: String, _ outcome: String, _ ok: Bool) -> Void)?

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
    /// The agent's latest message in this turn. Spoken only if it's the last one and says
    /// something the screen doesn't already show; a message before a tool call is a caption.
    private var pendingSay: String?
    /// What Murmur said last, so the microphone can tell its voice from yours.
    private var lastSpoken = ""
    /// With nothing said, the microphone stays open until this time (and while Murmur talks).
    private var listenUntil = Date.distantPast
    private var failedTurn = false
    /// The last thing it did ("Opening YouTube"), for the history when it says only "Done."
    private var lastDone = ""

    private func outcome() -> String {
        if failedTurn { return reply }
        if let said = pendingSay, !Self.isJustConfirmation(said) { return said }
        if !lastDone.isEmpty { return lastDone.replacingOccurrences(of: "Opening ", with: "Opened ") }
        return pendingSay ?? reply
    }
    private let log = Logger(subsystem: "app.murmur.mac", category: "Agent")

    private let makeBrain: (() -> AgentBrain)?

    init(assistant: AssistantCenter, defaults: UserDefaults, makeBrain: (() -> AgentBrain)? = nil) {
        self.assistant = assistant
        self.defaults = defaults
        self.makeBrain = makeBrain
        // Ask and do are one thing now: the agent answers questions too. (Settings → Ask & Do turns it all off.)
        enabled = true
        defaults.removeObject(forKey: "agentEnabled")
        toolbox.activity = { [weak self] text in self?.activity = text; self?.caption = text; self?.lastDone = text }
        toolbox.updateCard = { [weak self] id, arguments in self?.upsert(id, arguments) }
        toolbox.confirm = { [weak self] question, button, card in
            await self?.askApproval(question, button: button, card: card) ?? false
        }
        quick.confirm = { [weak self] question, button in await self?.askApproval(question, button: button, card: nil) ?? false }
        quick.typeText = { [weak self] words in await self?.toolbox.typeText?(words) ?? "Murmur is closing." }
        quick.clearPointer = { [weak self] in self?.clearPointer?() }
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
        quick.badges.hide()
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
        listenUntil = Date().addingTimeInterval(20)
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
            self.pendingSay = nil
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
        while !Task.isCancelled, phase != .off {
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
            var lastText = "", changed = opened, loud = Date.distantPast, spoke = false, fast = false
            while !Task.isCancelled, phase != .off {
                try? await Task.sleep(for: .milliseconds(100))
                // Murmur's own voice, heard through the speakers, isn't you.
                let raw = liveTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
                let text = Self.withoutEcho(raw, of: lastSpoken)
                let words = text.split(separator: " ").count
                if inputLevel() > 0.5 { loud = Date() }
                if text != lastText { lastText = text; changed = Date() }
                // Over its voice it takes two words of yours, so a stray echo doesn't count.
                if words >= (assistant.isSpeaking ? 2 : 1) { spoke = true }
                if spoke { heard = text }
                // You talked over Murmur: it stops to listen.
                if spoke, assistant.isSpeaking { assistant.stopSpeaking() }
                if assistant.isSpeaking { listenUntil = max(listenUntil, Date().addingTimeInterval(7)) }
                if released { break }
                if held { continue }
                // Done talking: the words stopped changing and the room went quiet. In a noisy room
                // (a fan, music) the words alone decide, a little later.
                let still = Date().timeIntervalSince(changed), quiet = Date().timeIntervalSince(loud)
                // A short command Murmur does itself ("scroll down", "next tab", "click 4") goes as soon as you stop.
                if spoke, still > 0.38, quiet > 0.3, isQuick(text) { fast = true; break }
                if spoke, still > 0.9, quiet > 0.6 || still > 1.8 { break }
                if spoke, Date().timeIntervalSince(opened) > 45 { break }
                // Nothing said and nothing to wait for: the microphone closes. It stays open while
                // Murmur works, talks or asks, and for a moment after it answers, for a follow-up.
                if !spoke, !working, approval == nil, !assistant.isSpeaking, Date() > listenUntil { break }
            }
            let send = spoke || released
            released = false
            if Task.isCancelled || phase == .off { return }
            if !send {
                await cancelListening?()
                micOpen = false; heard = ""
                if phase == .listening { phase = .idle }
                scheduleIdleEnd()
                return
            }
            let spoken = lastSpoken
            var words: String
            if fast {
                // What was heard live is enough for a short command: no second pass over the audio.
                words = lastText
                await cancelListening?()
            } else {
                words = Self.withoutEcho(((try? await finishListening?()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), of: spoken)
            }
            micOpen = false; heard = ""
            guard !words.isEmpty, phase != .off else { continue }
            lastSpoken = ""
            await dispatch(words)
        }
    }

    /// A short, exact command that Murmur runs itself, safe to send the moment you pause.
    private func isQuick(_ text: String) -> Bool {
        guard !working, approval == nil, let action = QuickAction.parse(text, numbersShowing: quick.numbersShowing) else { return false }
        switch action {
        case .more: return quick.canContinue
        case .click, .find: return false   // a name can go on ("click search and type…")
        default: return true
        }
    }

    /// What you said, without Murmur's own sentence at the start of it, as the microphone hears
    /// it through the speakers: the longest opening stretch that is mostly that sentence's words.
    static func withoutEcho(_ heard: String, of spoken: String) -> String {
        let said = Set(tokens(spoken))
        guard !said.isEmpty, !heard.isEmpty else { return heard }
        let words = heard.split(separator: " ").map(String.init)
        var cut = 0, matched = 0
        for (index, word) in words.enumerated() {
            let token = tokens(word).first ?? ""
            if said.contains(token) { matched += 1 } else if token.isEmpty { matched += 1 }
            if said.contains(token), Double(matched) >= 0.6 * Double(index + 1) { cut = index + 1 }
        }
        return words.dropFirst(cut).joined(separator: " ")
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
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
        // "Scroll down", "next tab", "click Search", "show numbers": done here, at once.
        if !working, let action = QuickAction.parse(words, numbersShowing: quick.numbersShowing) {
            let started = Date()
            if let outcome = await quick.run(action) {
                RequestTrace.log("quick: \(outcome.text) in \(RequestTrace.ms(since: started))")
                caption = outcome.text; reply = outcome.text; mark = outcome.symbol
                record?(words, outcome.text, outcome.ok)
                listenUntil = outcome.awaitsNumber ? Date().addingTimeInterval(25) : Date()
                if phase != .off { phase = micOpen ? .listening : .idle }
                if outcome.awaitsNumber, autoListen, listenTask == nil { listen() }
                scheduleIdleEnd()
                return
            }
        }
        // "Open Spotify", "pause", "volume 30": done right away, no AI round trip.
        if !working, let commands = toolbox.commands, let quick = commands.instant(words) {
            RequestTrace.log("instant: \(quick.title)")
            let outcome = await commands.runInstant(quick, text: words)
            caption = outcome.text; reply = outcome.text; mark = outcome.ok ? "checkmark" : nil
            if outcome.ok { listenUntil = Date() } else { voice(Self.short(outcome.text)) }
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
        activity = "Thinking"; caption = "Thinking"; reply = ""; mark = nil
        pendingSay = nil; failedTurn = false; lastDone = ""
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
                self.pendingSay = nil
                self.failedTurn = true
                self.reply = error.localizedDescription
                self.voice(Self.short(error.localizedDescription))
            }
            guard let self, !Task.isCancelled else { return }
            // The last thing it said is spoken if it tells you something. "Opened YouTube" isn't:
            // you're looking at it. Then the microphone closes, unless it's waiting for an answer.
            let answered = self.pendingSay.map { !Self.isJustConfirmation($0) } ?? false
            self.record?(words, self.outcome(), !self.failedTurn)
            if answered, let last = self.pendingSay {
                self.voice(last)
                self.listenUntil = Date().addingTimeInterval(8)
            } else {
                self.listenUntil = Date()
            }
            self.pendingSay = nil
            self.working = false
            self.activity = ""
            self.clearPointer?()
            if self.phase != .off { self.phase = self.micOpen ? .listening : .idle }
            // It answered or asked something: listen for a follow-up.
            if self.phase != .off, self.autoListen, self.listenTask == nil, answered { self.listen() }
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
        pendingSay = spoken
    }

    private func voice(_ sentence: String) {
        lastSpoken = sentence
        RequestTrace.log("spoken: \(sentence)")
        assistant.speak(sentence)
    }

    /// "Opened YouTube." "Done." "Added the row.": the screen already says it, so Murmur doesn't.
    static func isJustConfirmation(_ text: String) -> Bool {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if plain.isEmpty { return true }
        guard !plain.contains("?") else { return false }
        let lower = plain.lowercased()
        let words = lower.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }
        guard words.count <= 12, let first = words.first.map(String.init) else { return false }
        let warnings: Set<String> = ["but", "not", "no", "cannot", "failed", "couldn't", "couldn’t", "can't", "can’t", "didn't",
                                     "didn’t", "wasn't", "wasn’t", "isn't", "isn’t", "won't", "won’t", "however", "only"]
        if words.contains(where: { warnings.contains(String($0)) }) { return false }
        let openers = ["done", "opened", "opening", "added", "clicked", "typed", "pressed", "scrolled", "switched", "closed",
                       "moved", "created", "saved", "set", "turned", "started", "played", "playing", "paused", "searched",
                       "showing", "here", "there", "ok", "okay", "all", "got", "it's", "it’s", "now", "filled", "pasted",
                       "selected", "copied", "renamed", "replaced", "updated", "changed", "put", "went", "on"]
        return openers.contains(first)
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
              cards: [AgentCard] = [], approval: Approval? = nil, working: Bool = false, mark: String? = nil) {
        self.mark = mark
        self.phase = phase; self.heard = heard; self.request = request; self.reply = reply; self.activity = activity
        self.caption = working ? (activity.isEmpty ? reply : activity) : reply
        self.cards = cards; self.approval = approval; self.working = working
    }
}
