import AppKit
import SwiftUI

// MARK: What you said

/// Things you say to Murmur that it simply does, on this Mac, with no AI and no screenshot:
/// scrolling, tabs, back and forward, zoom, find, text shortcuts, clicking a button by its
/// name, and numbered badges for the rest. Only a whole, exact phrase counts; anything
/// more goes to the agent, so "scroll down to the comments" isn't cut short.
enum QuickAction: Equatable {
    enum Way: String, Equatable { case up, down }
    enum Amount: Equatable { case normal, bit, lot, page, edge }

    case scroll(Way, Amount)
    /// "A little more": the last scroll again, a bit.
    case more
    /// A keyboard shortcut in the app in front.
    case keys(String, title: String, symbol: String)
    /// "Find ferry tickets": open find and type it.
    case find(String)
    /// "Click Search": the one control with that name in the front window.
    case click(String)
    case showNumbers, hideNumbers
    /// "Click 4" while the numbers are showing.
    case pick(Int)

    static func parse(_ said: String, numbersShowing: Bool = false) -> QuickAction? {
        let text = plain(said)
        guard !text.isEmpty, text.split(separator: " ").count <= 9 else { return nil }
        if let shortcut = shortcuts[text] { return shortcut }
        if let scroll = scroll(text) { return scroll }
        if ["a little more", "a bit more", "a little bit more", "more", "keep going", "keep scrolling", "further",
            "a little further", "a bit further", "even more", "some more", "little more", "bit more"].contains(text) { return .more }
        if let tab = tab(text) { return tab }
        if ["show numbers", "show the numbers", "show me the numbers", "number the buttons", "number everything",
            "show me numbers", "label the buttons", "show labels"].contains(text) { return .showNumbers }
        if ["hide numbers", "hide the numbers", "no numbers", "clear the numbers", "remove the numbers"].contains(text) { return .hideNumbers }
        if let number = pick(text, numbersShowing: numbersShowing) { return .pick(number) }
        if let query = after(text, ["find on the page ", "find on page ", "search the page for ", "find "]) {
            let cleaned = query.replacingOccurrences(of: " on the page", with: "").replacingOccurrences(of: " on this page", with: "")
            return cleaned.isEmpty || cleaned.split(separator: " ").count > 6 ? nil : .find(cleaned)
        }
        if let name = clickTarget(text) { return .click(name) }
        return nil
    }

    /// Lowercase words, without "hey Murmur, can you … please".
    static func plain(_ said: String) -> String {
        var text = said.lowercased().replacingOccurrences(of: "’", with: "'")
        text = String(text.map { $0.isLetter || $0.isNumber || $0 == "'" || $0 == " " ? $0 : " " })
        text = text.split(separator: " ").joined(separator: " ")
        let front = ["hey murmur ", "ok murmur ", "okay murmur ", "murmur ", "can you please ", "could you please ", "can you ",
                     "could you ", "would you ", "will you ", "please ", "just ", "now ", "ok ", "okay ", "and ", "so ", "um ", "uh "]
        let back = [" please", " for me", " now", " thanks", " thank you", " murmur"]
        var changed = true
        while changed {
            changed = false
            for prefix in front where text.hasPrefix(prefix) { text.removeFirst(prefix.count); changed = true }
            for suffix in back where text.hasSuffix(suffix) { text.removeLast(suffix.count); changed = true }
        }
        return text
    }

    private static func after(_ text: String, _ prefixes: [String]) -> String? {
        for prefix in prefixes where text.hasPrefix(prefix) && text.count > prefix.count { return String(text.dropFirst(prefix.count)) }
        return nil
    }

    private static func scroll(_ text: String) -> QuickAction? {
        switch text {
        case "page down", "next page", "scroll a page", "scroll down a page", "scroll one page", "down a page": return .scroll(.down, .page)
        case "page up", "previous page", "scroll up a page", "up a page": return .scroll(.up, .page)
        case "scroll to the top", "go to the top", "back to the top", "top of the page", "scroll all the way up", "to the top",
             "go to the top of the page", "scroll to top", "jump to the top": return .scroll(.up, .edge)
        case "scroll to the bottom", "go to the bottom", "bottom of the page", "scroll all the way down", "to the bottom",
             "go to the bottom of the page", "scroll to bottom", "jump to the bottom": return .scroll(.down, .edge)
        case "scroll", "keep scrolling down": return .scroll(.down, .normal)
        default: break
        }
        var words = text.split(separator: " ").map(String.init)
        guard let first = words.first, ["scroll", "go", "move", "swipe"].contains(first) else { return nil }
        words.removeFirst()
        if words.first == "the", words.count > 1, ["page", "screen"].contains(words[1]) { words.removeFirst(2) }
        if ["page", "screen"].contains(words.first ?? "") { words.removeFirst() }
        guard let way = words.first.flatMap({ Way(rawValue: $0) }) else { return nil }
        // "go down" alone is too vague to be a scroll; "go down a bit" isn't.
        let rest = words.dropFirst().joined(separator: " ")
        if first == "go" || first == "move", rest.isEmpty { return nil }
        switch rest {
        case "": return .scroll(way, .normal)
        case "a bit", "a little", "a little bit", "slightly", "a touch", "just a bit", "a tiny bit", "a smidge": return .scroll(way, .bit)
        case "a lot", "a bunch", "way more", "a ways", "lots", "more", "further", "some more": return .scroll(way, .lot)
        case "a page", "one page": return .scroll(way, .page)
        default: return nil
        }
    }

    private static let numberWords = ["one": 1, "two": 2, "to": 2, "too": 2, "three": 3, "four": 4, "for": 4, "five": 5, "six": 6,
                                      "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
                                      "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
                                      "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60]

    /// "12", "twelve", "twenty one".
    static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty, words.count <= 2 else { return nil }
        var total = 0
        for word in words {
            guard let value = numberWords[word] else { return nil }
            total += value
        }
        return total
    }

    private static func pick(_ text: String, numbersShowing: Bool) -> Int? {
        // "Number 4" always means a badge; "click 4", "4" only while badges are up.
        if let rest = after(text, ["click on number ", "click number ", "press number ", "tap number ", "pick number ",
                                   "choose number ", "select number ", "number "]) { return number(rest) }
        guard numbersShowing else { return nil }
        if let rest = after(text, ["click on ", "click ", "press ", "tap ", "pick ", "choose ", "select ", "open "]), let value = number(rest) { return value }
        return number(text)
    }

    private static func tab(_ text: String) -> QuickAction? {
        if let rest = after(text, ["switch to tab ", "go to tab ", "tab number ", "tab ", "open tab "]), let index = number(rest), (1...8).contains(index) {
            return .keys("cmd+\(index)", title: "Tab \(index)", symbol: "square.on.square")
        }
        if let rest = after(text, ["switch to the ", "go to the "]), rest.hasSuffix(" tab") {
            let ordinal = String(rest.dropLast(4))
            let ordinals = ["first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8]
            if let index = ordinals[ordinal] { return .keys("cmd+\(index)", title: "Tab \(index)", symbol: "square.on.square") }
        }
        return nil
    }

    /// "click search", "press the play button", "tap on sign in": a name of up to five words.
    private static func clickTarget(_ text: String) -> String? {
        guard var name = after(text, ["click on the ", "click on ", "click the ", "click ", "press the ", "press ", "tap on the ",
                                      "tap on ", "tap the ", "tap ", "hit the ", "hit "]) else { return nil }
        for suffix in [" button", " link", " tab", " icon", " option"] where name.hasSuffix(suffix) && name.count > suffix.count {
            name.removeLast(suffix.count)
        }
        let words = name.split(separator: " ")
        guard !words.isEmpty, words.count <= 5, number(name) == nil else { return nil }
        // "Click it", "click that", "click here": which one is for the agent to work out.
        if ["it", "that", "this", "here", "there", "that one", "this one", "the first one", "the first result", "the link",
            "the button", "on it", "on that", "enter", "return"].contains(name) { return nil }
        return name
    }

    private static let shortcuts: [String: QuickAction] = {
        var table: [String: QuickAction] = [:]
        func add(_ phrases: [String], _ chord: String, _ title: String, _ symbol: String) {
            for phrase in phrases { table[phrase] = .keys(chord, title: title, symbol: symbol) }
        }
        add(["next tab", "go to the next tab", "switch to the next tab", "tab right", "the next tab"], "ctrl+tab", "Next tab", "arrow.right.square")
        add(["previous tab", "go to the previous tab", "switch to the previous tab", "tab left", "the previous tab",
             "go back a tab", "prior tab"], "ctrl+shift+tab", "Previous tab", "arrow.left.square")
        add(["last tab", "go to the last tab", "switch to the last tab", "the last tab"], "cmd+9", "Last tab", "square.on.square")
        add(["new tab", "open a new tab", "open new tab", "a new tab"], "cmd+t", "New tab", "plus.square.on.square")
        add(["close tab", "close this tab", "close the tab"], "cmd+w", "Closed the tab", "xmark.square")
        add(["reopen tab", "reopen closed tab", "reopen the closed tab", "reopen the last tab", "bring back that tab",
             "undo close tab", "reopen that tab"], "cmd+shift+t", "Reopened the tab", "arrow.uturn.backward.square")
        add(["go back", "back", "go back a page", "back a page"], "cmd+[", "Back", "chevron.backward")
        add(["go forward", "forward", "go forward a page"], "cmd+]", "Forward", "chevron.forward")
        add(["reload", "refresh", "reload the page", "refresh the page", "reload page", "refresh page"], "cmd+r", "Reloaded", "arrow.clockwise")
        add(["zoom in", "make it bigger", "bigger", "make the text bigger", "zoom in a bit"], "cmd+=", "Zoomed in", "plus.magnifyingglass")
        add(["zoom out", "make it smaller", "smaller", "make the text smaller", "zoom out a bit"], "cmd+-", "Zoomed out", "minus.magnifyingglass")
        add(["reset zoom", "actual size", "normal size", "zoom to normal", "reset the zoom"], "cmd+0", "Actual size", "1.magnifyingglass")
        add(["find on page", "find on the page", "find in page", "search the page", "find"], "cmd+f", "Find", "magnifyingglass")
        add(["address bar", "go to the address bar", "focus the address bar", "url bar", "location bar"], "cmd+l", "Address bar", "link")
        add(["select all", "select everything", "highlight everything", "highlight all"], "cmd+a", "Selected all", "selection.pin.in.out")
        add(["copy", "copy that", "copy this", "copy the selection", "copy it"], "cmd+c", "Copied", "doc.on.doc")
        add(["paste", "paste it", "paste that", "paste here"], "cmd+v", "Pasted", "doc.on.clipboard")
        add(["cut", "cut that", "cut it"], "cmd+x", "Cut", "scissors")
        add(["undo", "undo that", "undo it"], "cmd+z", "Undone", "arrow.uturn.backward")
        add(["redo", "redo that", "redo it"], "cmd+shift+z", "Redone", "arrow.uturn.forward")
        add(["bold", "bold that", "bold it", "bold the selection", "make it bold", "make that bold"], "cmd+b", "Bold", "bold")
        add(["italic", "italics", "italicize", "italicize that", "italicize the selection", "make it italic"], "cmd+i", "Italic", "italic")
        add(["underline", "underline that", "underline it", "underline the selection"], "cmd+u", "Underlined", "underline")
        add(["save", "save it", "save that", "save the file"], "cmd+s", "Saved", "square.and.arrow.down")
        add(["new window", "open a new window"], "cmd+n", "New window", "macwindow.badge.plus")
        add(["close window", "close this window", "close the window"], "cmd+shift+w", "Closed the window", "xmark.rectangle")
        add(["switch apps", "switch app", "previous app", "go to the previous app", "last app"], "cmd+tab", "Switched apps", "rectangle.2.swap")
        add(["full screen", "go full screen", "enter full screen", "exit full screen", "leave full screen"], "ctrl+cmd+f", "Full screen", "arrow.up.left.and.arrow.down.right")
        add(["escape", "press escape", "cancel that", "close that popup", "close the popup", "dismiss"], "escape", "Escape", "escape")
        add(["press enter", "press return", "hit enter", "hit return"], "return", "Enter", "return")
        add(["press tab", "next field", "go to the next field"], "tab", "Next field", "arrow.right.to.line")
        add(["previous field", "go to the previous field"], "shift+tab", "Previous field", "arrow.left.to.line")
        add(["press space", "hit space", "spacebar"], "space", "Space", "space")
        add(["left", "press left", "left arrow", "press the left arrow"], "left", "Left", "arrow.left")
        add(["right", "press right", "right arrow", "press the right arrow"], "right", "Right", "arrow.right")
        add(["press up", "up arrow", "press the up arrow"], "up", "Up", "arrow.up")
        add(["press down", "down arrow", "press the down arrow"], "down", "Down", "arrow.down")
        add(["minimize", "minimize this", "minimize the window", "hide this window"], "cmd+m", "Minimized", "minus.rectangle")
        add(["hide this app", "hide the app", "hide it"], "cmd+h", "Hidden", "eye.slash")
        add(["quit this app", "quit the app", "quit it", "close the app"], "cmd+q", "Quit", "xmark.circle")
        return table
    }()
}

// MARK: Scrolling

/// Smooth scrolling, the way a trackpad does it: many small pixel steps that ease out.
enum Scroller {
    /// Scrolls `pixels` (positive = down the page) at a spot in Accessibility coordinates (y down).
    /// The mouse goes there for the moment it takes, if it isn't over that window already, then back.
    @MainActor static func scroll(_ pixels: CGFloat, at spot: CGPoint, inside window: CGRect?) async {
        let yours = CGEvent(source: nil)?.location
        let over = yours.map { point in window?.contains(point) ?? false } ?? false
        let at = over ? yours! : spot
        if !over { CGWarpMouseCursorPosition(at) }
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = HandsWatch.marker
        let steps = 16
        var sent: CGFloat = 0
        for step in 1...steps {
            // Ease out: most of the distance early, then settle.
            let progress = 1 - pow(1 - CGFloat(step) / CGFloat(steps), 3)
            let target = (pixels * progress).rounded()
            let delta = Int32(target - sent)
            sent = target
            if delta != 0, let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: -delta, wheel2: 0, wheel3: 0) {
                event.location = at
                event.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(14))
        }
        if !over, let yours { CGWarpMouseCursorPosition(yours); CGAssociateMouseAndMouseCursorPosition(1) }
    }

    /// The front app's window, in Accessibility coordinates.
    @MainActor static func frontWindow() -> (pid: pid_t, frame: CGRect)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        guard let window = ScreenReader.element(root, kAXFocusedWindowAttribute) ?? ScreenReader.element(root, kAXMainWindowAttribute),
              let frame = ScreenReader.frame(window) else { return nil }
        return (app.processIdentifier, frame)
    }

    static func distance(_ amount: QuickAction.Amount, windowHeight: CGFloat) -> CGFloat {
        switch amount {
        case .bit: return 180
        case .normal: return max(360, windowHeight * 0.45)
        case .lot: return max(900, windowHeight * 1.2)
        case .page, .edge: return max(420, windowHeight * 0.82)
        }
    }
}

// MARK: Doing it

/// Runs quick actions. Each comes back with a few words and a symbol for the pill, or nil
/// when it isn't something to do locally after all (the agent takes it from there).
@MainActor
final class QuickRunner {
    struct Outcome: Equatable {
        let text: String
        let symbol: String
        var ok = true
        /// Keep the microphone open: Murmur is waiting for a number.
        var awaitsNumber = false
    }

    var pointAt: ((CGPoint, String) -> Void)?
    var pressed: ((CGPoint) -> Void)?
    var clearPointer: (() -> Void)?
    var typeText: ((String) async -> String?)?
    var confirm: ((String, String) async -> Bool)?
    let badges = NumberBadges()

    private let reader = ScreenReader()
    private var lastScroll: (way: QuickAction.Way, at: Date)?
    private var numbered: [Int: ScreenReader.Node] = [:]

    var numbersShowing: Bool { badges.isShowing }

    /// Whether "a little more" means something right now.
    var canContinue: Bool { lastScroll.map { Date().timeIntervalSince($0.at) < 20 } ?? false }

    func run(_ action: QuickAction) async -> Outcome? {
        guard AXIsProcessTrusted() else { return nil }
        if case .pick = action {} else if case .hideNumbers = action {} else if badges.isShowing { badges.hide() }
        switch action {
        case .scroll(let way, let amount):
            return await scroll(way, amount)
        case .more:
            guard let last = lastScroll, canContinue else { return nil }
            return await scroll(last.way, .bit)
        case .keys(let chord, let title, let symbol):
            guard let (code, flags) = AgentInput.chord(chord) else { return nil }
            lastScroll = nil
            AgentInput.press(code, flags)
            return Outcome(text: title, symbol: symbol)
        case .find(let query):
            guard let (code, flags) = AgentInput.chord("cmd+f"), let typeText else { return nil }
            AgentInput.press(code, flags)
            try? await Task.sleep(for: .milliseconds(180))
            if let problem = await typeText(query) { return Outcome(text: problem, symbol: "exclamationmark.magnifyingglass", ok: false) }
            return Outcome(text: "Finding “\(query)”", symbol: "magnifyingglass")
        case .click(let name):
            return await click(named: name)
        case .showNumbers:
            return showNumbers()
        case .hideNumbers:
            badges.hide(); numbered = [:]
            return Outcome(text: "Numbers hidden", symbol: "number")
        case .pick(let number):
            return await pick(number)
        }
    }

    // MARK: Scroll

    private func scroll(_ way: QuickAction.Way, _ amount: QuickAction.Amount) async -> Outcome? {
        lastScroll = (way, Date())
        let symbol = way == .down ? "arrow.down" : "arrow.up"
        if amount == .edge {
            AgentInput.press(way == .down ? 125 : 126, .maskCommand)
            return Outcome(text: way == .down ? "To the bottom" : "To the top", symbol: way == .down ? "arrow.down.to.line" : "arrow.up.to.line")
        }
        guard let window = Scroller.frontWindow() else { return nil }
        let pixels = Scroller.distance(amount, windowHeight: window.frame.height)
        let spot = CGPoint(x: window.frame.midX, y: window.frame.minY + window.frame.height * 0.55)
        await Scroller.scroll(way == .down ? pixels : -pixels, at: spot, inside: window.frame)
        let words = amount == .bit ? "a bit" : amount == .lot ? "a lot" : amount == .page ? "a page" : ""
        return Outcome(text: ("Scrolled \(way.rawValue) " + words).trimmingCharacters(in: .whitespaces), symbol: symbol)
    }

    // MARK: Click by name

    private static let clickable: Set<String> = AXHands.pressRoles.union(AXHands.textRoles).union(["AXStaticText", "AXCell", "AXHeading", "AXImage"])

    /// The one control called that in the front window, pressed without moving your mouse.
    /// Several with the same name: they get numbers and you pick. None: the agent looks.
    private func click(named name: String) async -> Outcome? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        _ = reader.read(front, maxLines: 600, maxCharacters: 40_000)
        let wanted = QuickAction.plain(name)
        let named = reader.nodes.values.filter { Self.clickable.contains($0.role) && $0.frame != nil }
        var matches = named.filter { QuickAction.plain($0.label) == wanted }
        if matches.isEmpty {
            matches = named.filter { node in
                let label = " " + QuickAction.plain(node.label) + " "
                return label.count <= wanted.count + 40 && label.contains(" " + wanted + " ")
            }
        }
        // A control and the text inside it are one thing: keep the one you can press.
        let pressable = matches.filter { AXHands.pressRoles.contains($0.role) || AXHands.textRoles.contains($0.role) }
        if !pressable.isEmpty { matches = pressable }
        guard !matches.isEmpty else { return nil }
        if matches.count > 1 {
            let sorted = matches.sorted { ($0.frame!.minY, $0.frame!.minX) < ($1.frame!.minY, $1.frame!.minX) }.prefix(9)
            show(Array(sorted))
            return Outcome(text: "\(sorted.count) called “\(name)”. Which number?", symbol: "number", awaitsNumber: true)
        }
        return await press(matches[0], name: matches[0].label.isEmpty ? name : matches[0].label)
    }

    private func press(_ node: ScreenReader.Node, name: String) async -> Outcome? {
        guard let frame = ScreenReader.frame(node.element) ?? node.frame else { return nil }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let target = AXHands.actionable(from: node.element)
        let labels = [name] + (target?.labels ?? [])
        if labels.contains(where: ScreenClick.isRisky) {
            guard let confirm, await confirm("Click “\(name)”?", "Click") else {
                return Outcome(text: "Didn't click “\(name)”", symbol: "hand.raised", ok: false)
            }
        }
        let spot = ScreenClick.global(center)
        pointAt?(spot, name)
        try? await Task.sleep(for: .milliseconds(260))
        if let target, AXHands.perform(target) {
            pressed?(spot)
        } else {
            guard await HandsWatch.shared.waitUntilIdle(quiet: 0.3, timeout: 2) else { return nil }
            NSRunningApplication(processIdentifier: node.pid)?.activate()
            pressed?(spot)
            AgentInput.click(at: center)
        }
        Task { try? await Task.sleep(for: .milliseconds(700)); clearPointer?() }
        return Outcome(text: "Clicked “\(name)”", symbol: "cursorarrow.click")
    }

    // MARK: Numbers

    private func showNumbers() -> Outcome? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        _ = reader.read(front, maxLines: 900, maxCharacters: 60_000)
        let visible = NSScreen.screens.reduce(CGRect.null) { $0.union(Self.axRect($1.frame)) }
        var picked: [ScreenReader.Node] = []
        for node in reader.nodes.keys.sorted().compactMap({ reader.nodes[$0] }) {
            guard AXHands.pressRoles.contains(node.role) || AXHands.textRoles.contains(node.role),
                  let frame = node.frame, frame.width >= 6, frame.height >= 6, visible.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            // Two badges in the same spot can't be told apart: keep the first.
            if picked.contains(where: { abs($0.frame!.minX - frame.minX) < 14 && abs($0.frame!.minY - frame.minY) < 10 }) { continue }
            picked.append(node)
            if picked.count == 60 { break }
        }
        guard !picked.isEmpty else { return Outcome(text: "Nothing to number here", symbol: "number", ok: false) }
        show(picked)
        return Outcome(text: "Say a number", symbol: "number", awaitsNumber: true)
    }

    private func show(_ nodes: [ScreenReader.Node]) {
        numbered = [:]
        var marks: [NumberBadges.Badge] = []
        for (index, node) in nodes.enumerated() {
            numbered[index + 1] = node
            guard let frame = node.frame else { continue }
            marks.append(NumberBadges.Badge(number: index + 1, rect: Self.appKitRect(frame)))
        }
        badges.show(marks)
    }

    private func pick(_ number: Int) async -> Outcome? {
        guard let node = numbered[number] else {
            return numbered.isEmpty ? nil : Outcome(text: "There's no \(number)", symbol: "number", ok: false, awaitsNumber: true)
        }
        badges.choose(number)
        try? await Task.sleep(for: .milliseconds(160))
        badges.hide()
        let name = node.label.isEmpty ? "number \(number)" : node.label
        numbered = [:]
        return await press(node, name: name)
    }

    /// Accessibility (y down from the top of the main screen) ↔ AppKit (y up).
    static func appKitRect(_ rect: CGRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    static func axRect(_ rect: CGRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
}

// MARK: The badges

/// Numbered badges over the controls in the front window, so anything can be clicked by
/// saying its number. They pop in quickly, one after another, and leave after 25 seconds.
@MainActor
final class NumberBadges: ObservableObject {
    struct Badge: Identifiable, Equatable {
        var id: Int { number }
        let number: Int
        /// The control, in global AppKit coordinates (y up).
        let rect: CGRect
    }

    @Published private(set) var badges: [Badge] = []
    @Published private(set) var chosen: Int?
    @Published private(set) var shownAt = Date.distantPast
    private var panels: [NSPanel] = []
    private var hideTask: Task<Void, Never>?

    var isShowing: Bool { !badges.isEmpty }

    func show(_ list: [Badge]) {
        chosen = nil
        badges = list
        shownAt = Date()
        makePanels()
        for panel in panels { panel.orderFrontRegardless() }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func choose(_ number: Int) { chosen = number }

    /// For the screen renders: badges with no windows.
    func showForPreview(_ list: [Badge]) { badges = list; shownAt = Date() }

    func hide() {
        hideTask?.cancel()
        guard !badges.isEmpty else { return }
        badges = []; chosen = nil
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, self.badges.isEmpty else { return }
            for panel in self.panels { panel.orderOut(nil) }
        }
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
            panel.contentView = NSHostingView(rootView: NumberBadgesScreen(model: self, frame: frame))
            panel.setFrame(frame, display: false)
            return panel
        }
    }
}

struct NumberBadgesScreen: View {
    @ObservedObject var model: NumberBadges
    let frame: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(model.badges.enumerated()), id: \.element.id) { index, badge in
                if frame.intersects(badge.rect) {
                    let local = CGPoint(x: badge.rect.minX - frame.minX, y: frame.maxY - badge.rect.maxY)
                    NumberBadgeView(badge: badge, chosen: model.chosen, delay: Double(min(index, 30)) * 0.008, shownAt: model.shownAt)
                        .position(x: max(14, local.x + 2), y: max(12, local.y + 2))
                }
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
    }
}

/// One badge: a small blue capsule with the number, pinned to the control's top-left corner,
/// with a thin outline around the control so you can tell what it belongs to.
struct NumberBadgeView: View {
    let badge: NumberBadges.Badge
    let chosen: Int?
    let delay: Double
    let shownAt: Date
    @State private var shown = false

    private var isChosen: Bool { chosen == badge.number }
    private var dimmed: Bool { chosen != nil && !isChosen }
    private static let blue = Color(red: 61 / 255, green: 139 / 255, blue: 1)

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Self.blue.opacity(isChosen ? 0.95 : 0.38), lineWidth: isChosen ? 2 : 1)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.blue.opacity(isChosen ? 0.16 : 0.04)))
                .frame(width: max(badge.rect.width, 12), height: max(badge.rect.height, 12))
                .offset(x: -2, y: -2)
            Text("\(badge.number)")
                .font(.system(size: 11.5, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5.5).frame(minWidth: 20, minHeight: 18)
                .background(Capsule().fill(LinearGradient(colors: [Self.blue.mix(with: .white, by: 0.18), Self.blue],
                                                           startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1.5)
                .offset(x: -8, y: -7)
        }
        .frame(width: max(badge.rect.width, 12), height: max(badge.rect.height, 12), alignment: .topLeading)
        .opacity(shown ? (dimmed ? 0.25 : 1) : 0)
        .scaleEffect(shown ? (isChosen ? 1.08 : 1) : 0.6, anchor: .topLeading)
        .animation(.spring(response: 0.28, dampingFraction: 0.72).delay(shown ? 0 : delay), value: shown)
        .animation(.spring(response: 0.22, dampingFraction: 0.7), value: chosen)
        // Centred on its own frame, so `position` above places its top-left at the control's corner.
        .offset(x: max(badge.rect.width, 12) / 2, y: max(badge.rect.height, 12) / 2)
        .onAppear { shown = true }
        .id(shownAt)
    }
}
