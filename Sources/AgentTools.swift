import AppKit
import ApplicationServices

// MARK: Cards

/// Something the agent puts on screen instead of saying it: numbers, a chart, a
/// list, a draft waiting for your OK, or how a job is going.
struct AgentCard: Identifiable, Equatable {
    enum Kind: String, CaseIterable { case stats, bars, list, draft, progress, note }
    struct Stat: Equatable { var value: String; var label: String }
    struct Bar: Equatable { var label: String; var value: Double; var highlight: Bool }
    struct Item: Equatable { var title: String; var detail: String; var state: String }

    var id: String
    var kind: Kind
    var title: String
    var subtitle = ""
    var status = ""
    /// An app name ("Mail") or an SF Symbol name.
    var icon = ""
    var stats: [Stat] = []
    var bars: [Bar] = []
    var items: [Item] = []
    var to = ""
    var subject = ""
    var body = ""
    var done = false
    /// Waiting for your OK on this card: the button's label ("Send").
    var asking: String?

    /// Fills in whatever the model sent; leaves the rest as it was.
    mutating func apply(_ arguments: [String: Any]) {
        func text(_ key: String) -> String? { (arguments[key] as? String).map { String($0.prefix(600)) } }
        if let value = text("kind"), let kind = Kind(rawValue: value) { self.kind = kind }
        if let value = text("title") { title = String(value.prefix(80)) }
        if let value = text("subtitle") { subtitle = String(value.prefix(120)) }
        if let value = text("status") { status = String(value.prefix(40)) }
        if let value = text("icon") { icon = value }
        if let value = text("to") { to = value }
        if let value = text("subject") { subject = value }
        if let value = arguments["body"] as? String { body = String(value.prefix(2000)) }
        if let value = arguments["done"] as? Bool { done = value }
        if let list = arguments["stats"] as? [[String: Any]] {
            stats = list.prefix(3).map { Stat(value: "\($0["value"] ?? "")", label: $0["label"] as? String ?? "") }
        }
        if let list = arguments["bars"] as? [[String: Any]] {
            bars = list.prefix(14).map {
                Bar(label: $0["label"] as? String ?? "", value: ($0["value"] as? NSNumber)?.doubleValue ?? 0,
                    highlight: $0["highlight"] as? Bool ?? false)
            }
        }
        if let list = arguments["items"] as? [[String: Any]] {
            items = list.prefix(8).map {
                Item(title: $0["title"] as? String ?? "", detail: $0["detail"] as? String ?? "", state: $0["state"] as? String ?? "")
            }
        }
    }
}

/// What a tool hands back to the model.
struct AgentToolResult {
    var text: String
    /// A screenshot, as a data URL.
    var image: String?
    var ok = true
}

// MARK: The tools the model gets

enum AgentToolSpec {
    private static let string: [String: Any] = ["type": "string"]
    private static let integer: [String: Any] = ["type": "integer"]
    private static let number: [String: Any] = ["type": "number"]
    private static let boolean: [String: Any] = ["type": "boolean"]
    private static func object(_ properties: [String: Any], _ required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }
    private static func array(_ item: [String: Any]) -> [String: Any] { ["type": "array", "items": item] }

    struct Tool { let name: String; let description: String; let schema: [String: Any] }

    static let all: [Tool] = [
        Tool(name: "look", description: """
            See the screen right now: the app in front, its window, and the controls and text in it, each with a number \
            you can pass to click or type. Set screenshot to true to also get a picture (charts, images, canvas apps, or \
            when the list comes back nearly empty). Set app to read another open app's window without switching to it.
            """, schema: object(["screenshot": boolean, "app": string])),
        Tool(name: "open", description: """
            Open an app by name, a website or URL, a System Settings page (x-apple.systempreferences: URL), or a file \
            or folder path, and bring it to the front. Set app to open a URL or file in a particular app, like Safari.
            """, schema: object(["target": string, "app": string], ["target"])),
        Tool(name: "click", description: """
            Click a control by its number from the last look, or a spot on the last screenshot (x, y in its pixels). \
            label says what it is, in a few words, and is shown to the user. Set double for a double-click. Anything \
            that sends, posts, pays, buys or deletes asks the user first automatically.
            """, schema: object(["element": integer, "x": number, "y": number, "label": string, "double": boolean], ["label"])),
        Tool(name: "type", description: """
            Type text into the field with that number from the last look (it is clicked into first), or wherever the text \
            cursor is. Set replace to true to replace what the field holds. Never presses Return.
            """, schema: object(["text": string, "element": integer, "replace": boolean], ["text"])),
        Tool(name: "press_keys", description: """
            Press keys in the app in front, for example "cmd+n", "tab", "return", "cmd+shift+t", "down down return". \
            Return in a chat or mail app asks the user first.
            """, schema: object(["keys": string], ["keys"])),
        Tool(name: "applescript", description: """
            Run AppleScript to work with Mac apps directly: Numbers, Keynote, Pages, Mail, Notes, Calendar, Reminders, \
            Contacts, Finder, Music, Safari and Chrome tabs. Prefer it to clicking whenever the app is scriptable: it is \
            faster and exact. Returns the script's result. Set consequential to true when it sends, deletes, moves to the \
            Trash or changes something that can't easily be undone, and say what it does in about: the user is asked first. \
            Shell commands are not allowed.
            """, schema: object(["script": string, "about": string, "consequential": boolean], ["script", "about"])),
        Tool(name: "murmur", description: """
            Run one of Murmur's own commands, phrased the way a person would say it: "play Drake on Spotify", "pause", \
            "next song", "volume 30", "timer 10 minutes", "remind me to call Dana tomorrow at 9", "add a note buy milk", \
            "turn on dark mode", "run the Shortcut Morning".
            """, schema: object(["command": string], ["command"])),
        Tool(name: "card", description: """
            Show or update a card on the user's screen. This is how you show things: numbers, a small chart, a list, a \
            draft, or the progress of a job. The user sees cards while you talk, so keep what you say short and put the \
            detail here. Use the same id to update a card (new status, ticked items, done). kind: stats (up to 3 big \
            numbers), bars (a small bar chart, up to 14 bars; highlight the one that matters), list (up to 8 rows; state \
            can be done, working, flag or empty), draft (a message: to, subject, body), progress (rows of a job, state \
            done, working or empty), note (a few lines of text). status is a word or two in the corner ("Drafting", \
            "Best month yet", "3 at risk"). icon is the app it came from ("Mail", "Numbers") or an SF Symbol name.
            """, schema: object([
                "id": string, "kind": ["type": "string", "enum": AgentCard.Kind.allCases.map(\.rawValue)],
                "title": string, "subtitle": string, "status": string, "icon": string,
                "stats": array(object(["value": string, "label": string], ["value", "label"])),
                "bars": array(object(["label": string, "value": number, "highlight": boolean], ["label", "value"])),
                "items": array(object(["title": string, "detail": string, "state": string], ["title"])),
                "to": string, "subject": string, "body": string, "done": boolean,
            ], ["id"])),
        Tool(name: "ask_user", description: """
            Ask the user to approve something and wait for their answer (they can say yes or no, or click). Use it before \
            anything that sends, posts, buys, deletes or can't be undone. For a message, show it as a draft card first and \
            pass that card's id, with button "Send". Returns approved or declined, and anything else they said.
            """, schema: object(["question": string, "button": string, "card": string], ["question"])),
        Tool(name: "wait", description: "Wait up to 5 seconds, for a page or app to finish loading.",
             schema: object(["seconds": number], ["seconds"])),
        Tool(name: "scroll", description: """
            Scroll the front window smoothly, like a trackpad: direction up or down, amount bit, normal, page or lot (or \
            top / bottom to jump to an end). Set element to scroll inside that part (a list or sidebar from the last look). \
            Returns what's on screen afterwards, so you don't need to look again.
            """, schema: object(["direction": string, "amount": string, "element": integer], ["direction"])),
    ]
}

// MARK: Reading the screen

/// Reads a window through Accessibility, the way VoiceOver does: every button,
/// field and line of text, numbered so the model can say which one to use.
@MainActor
final class ScreenReader {
    struct Node {
        let element: AXUIElement
        let role: String
        let label: String
        let frame: CGRect?
        let pid: pid_t
    }

    private(set) var nodes: [Int: Node] = [:]

    private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                     kAXValueAttribute, kAXPlaceholderValueAttribute, kAXChildrenAttribute,
                                     kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute] as CFArray
    private static let shown: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXMenuButton",
                                             "AXPopUpButton", "AXTab", "AXDisclosureTriangle", "AXSwitch", "AXToggle",
                                             "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSlider",
                                             "AXStaticText", "AXHeading", "AXImage", "AXCell", "AXRow", "AXIncrementor",
                                             "AXSegmentedControl", "AXColorWell", "AXDateField"]
    private static let roleNames = ["AXButton": "button", "AXCheckBox": "checkbox", "AXRadioButton": "radio button",
                                    "AXLink": "link", "AXMenuItem": "menu item", "AXMenuButton": "menu button",
                                    "AXPopUpButton": "pop-up", "AXTab": "tab", "AXDisclosureTriangle": "disclosure",
                                    "AXSwitch": "switch", "AXToggle": "toggle", "AXTextField": "text field",
                                    "AXTextArea": "text area", "AXComboBox": "combo box", "AXSearchField": "search field",
                                    "AXSlider": "slider", "AXStaticText": "text", "AXHeading": "heading", "AXImage": "image",
                                    "AXCell": "cell", "AXRow": "row", "AXIncrementor": "stepper",
                                    "AXSegmentedControl": "segmented", "AXColorWell": "color", "AXDateField": "date field"]

    /// The app's front window as numbered lines.
    func read(_ app: NSRunningApplication, maxLines: Int = 320, maxCharacters: Int = 14_000) -> String {
        nodes = [:]
        let pid = app.processIdentifier
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 1)
        let window = Self.element(root, kAXFocusedWindowAttribute) ?? Self.element(root, kAXMainWindowAttribute)
            ?? (Self.elements(root, kAXWindowsAttribute).first)
        guard let window else { return "\(app.localizedName ?? "The app") has no open window that Accessibility can read." }
        let windowFrame = Self.frame(window)
        var lines: [String] = []
        var characters = 0
        var visited = 0
        var next = 1
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        // Depth-first, in reading order; big tables and pages are cut off, not walked forever.
        while let (element, depth) = stack.popLast(), lines.count < maxLines, characters < maxCharacters, visited < 6000 {
            visited += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
                  let list = values as? [AnyObject], list.count == 10 else { continue }
            func text(_ index: Int) -> String {
                let value = list[index]
                if let string = value as? String { return string.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let number = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { return number.stringValue }
                return ""
            }
            let role = text(0), subrole = text(1)
            var frame: CGRect?
            if CFGetTypeID(list[7]) == AXValueGetTypeID(), CFGetTypeID(list[8]) == AXValueGetTypeID() {
                var point = CGPoint.zero, size = CGSize.zero
                if AXValueGetValue(list[7] as! AXValue, .cgPoint, &point), AXValueGetValue(list[8] as! AXValue, .cgSize, &size) {
                    frame = CGRect(origin: point, size: size)
                }
            }
            // Scrolled out of the window: not on screen, not worth reading.
            if let frame, let windowFrame, depth > 0, frame.width > 0, !frame.intersects(windowFrame) { continue }
            let kind = subrole == "AXSearchField" ? "AXSearchField" : role
            if Self.shown.contains(kind) {
                let title = text(2), description = text(3), value = text(4), placeholder = text(5)
                var name = [title, description].first { !$0.isEmpty } ?? ""
                var shownValue = value
                if kind == "AXStaticText" || kind == "AXHeading" { if name.isEmpty { name = value }; shownValue = "" }
                if name.isEmpty, !placeholder.isEmpty { name = placeholder }
                let enabled = (list[9] as? Bool) ?? true
                let worth = !name.isEmpty || !shownValue.isEmpty || ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXCell"].contains(kind)
                if worth, kind != "AXImage" || !name.isEmpty {
                    var line = "[\(next)] \(Self.roleNames[kind] ?? kind)"
                    if !name.isEmpty { line += " “\(name.prefix(140))”" }
                    if !shownValue.isEmpty, shownValue != name { line += " = “\(shownValue.prefix(160))”" }
                    if !enabled { line += " (dimmed)" }
                    nodes[next] = Node(element: element, role: kind, label: name.isEmpty ? shownValue : name, frame: frame, pid: pid)
                    next += 1
                    lines.append(line)
                    characters += line.count
                }
                // A text's children are only its runs: nothing more to read.
                if kind == "AXStaticText" || kind == "AXTextArea" { continue }
            }
            if let children = list[6] as? [AXUIElement] {
                for child in children.prefix(400).reversed() { stack.append((child, depth + 1)) }
            }
        }
        let windowTitle = Self.string(window, kAXTitleAttribute) ?? ""
        var header = "\(app.localizedName ?? "App")" + (windowTitle.isEmpty ? "" : " — window “\(windowTitle)”")
        if lines.count >= maxLines || characters >= maxCharacters { header += " (long: only the first part is listed)" }
        if lines.isEmpty { return header + "\nNothing readable through Accessibility. Look with screenshot: true." }
        return header + "\n" + lines.joined(separator: "\n")
    }

    static func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func elements(_ parent: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// Where it is now, in Accessibility coordinates (y down).
    static func frame(_ element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }
}

// MARK: Pressing without the pointer

/// Clicks that don't need the mouse: press a button or focus a text field through
/// Accessibility, so your pointer stays where you left it.
@MainActor
enum AXHands {
    enum Plan: Equatable { case press, focus, none }

    nonisolated static let pressRoles: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXLink", "AXMenuItem", "AXMenuButton",
                                          "AXPopUpButton", "AXTab", "AXDisclosureTriangle", "AXSwitch", "AXToggle",
                                          "AXMenuBarItem"]
    nonisolated static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    /// What a single left click on this element means, done through Accessibility instead.
    /// `exact`: this is the very element that was asked for (or is under the spot), so any
    /// element that says it can be pressed is pressed, as before. A parent must be a real control.
    nonisolated static func plan(role: String, subrole: String = "", actions: [String], focusSettable: Bool, exact: Bool = false) -> Plan {
        if textRoles.contains(role) || subrole == "AXSearchField" { return focusSettable ? .focus : .none }
        guard actions.contains(kAXPressAction as String) else { return .none }
        return exact || pressRoles.contains(role) ? .press : .none
    }

    struct Target {
        let element: AXUIElement
        let pid: pid_t
        let plan: Plan
        /// The best name for what gets clicked.
        let label: String
        /// Every name seen from the spot up to the target: a "Send" text inside a plain
        /// container still counts when deciding whether to ask first.
        let labels: [String]
    }

    /// The element itself or one of its nearest parents that can be pressed or focused.
    /// Nil when none can, or when it belongs to Murmur.
    static func actionable(from start: AXUIElement, levels: Int = 4) -> Target? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(start, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        var element: AXUIElement? = start
        var labels: [String] = []
        for level in 0...levels {
            guard let current = element else { break }
            let role = ScreenReader.string(current, kAXRoleAttribute) ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            let name = label(current)
            if !name.isEmpty { labels.append(name) }
            let subrole = ScreenReader.string(current, kAXSubroleAttribute) ?? ""
            var settable: DarwinBoolean = false
            AXUIElementIsAttributeSettable(current, kAXFocusedAttribute as CFString, &settable)
            let plan = plan(role: role, subrole: subrole, actions: ScreenReader.actions(current), focusSettable: settable.boolValue,
                            exact: level == 0)
            if plan != .none {
                return Target(element: current, pid: pid, plan: plan, label: name.isEmpty ? (labels.first ?? "") : name, labels: labels)
            }
            // Past the window or the app itself is not "the thing you clicked".
            element = ScreenReader.element(current, kAXParentAttribute)
        }
        return nil
    }

    /// What's under a spot (Accessibility coordinates), read through Accessibility.
    static func element(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    /// Every name from the spot up through its nearest parents, for the risk check.
    static func labels(around start: AXUIElement, levels: Int = 4) -> [String] {
        var pid: pid_t = 0
        guard AXUIElementGetPid(start, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier else { return [] }
        var element: AXUIElement? = start
        var names: [String] = []
        for _ in 0...levels {
            guard let current = element else { break }
            let role = ScreenReader.string(current, kAXRoleAttribute) ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            let name = label(current)
            if !name.isEmpty { names.append(name) }
            element = ScreenReader.element(current, kAXParentAttribute)
        }
        return names
    }

    static func label(_ element: AXUIElement) -> String {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = ScreenReader.string(element, attribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        let role = ScreenReader.string(element, kAXRoleAttribute) ?? ""
        if role == "AXStaticText", let text = ScreenReader.string(element, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            return String(text.prefix(140))
        }
        return ScreenReader.string(element, kAXPlaceholderValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Presses or focuses the target. True when the app says it worked.
    static func perform(_ target: Target) -> Bool {
        switch target.plan {
        case .press:
            return AXUIElementPerformAction(target.element, kAXPressAction as CFString) == .success
        case .focus:
            // Typing goes to the app in front, so the field's app comes forward; the pointer doesn't move.
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
                NSRunningApplication(processIdentifier: target.pid)?.activate()
            }
            guard AXUIElementSetAttributeValue(target.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { return false }
            let app = AXUIElementCreateApplication(target.pid)
            guard let focused = ScreenReader.element(app, kAXFocusedUIElementAttribute) else { return false }
            return CFEqual(focused, target.element)
        case .none:
            return false
        }
    }
}

// MARK: Your hands win

/// Notices when you use the mouse or keyboard, so the agent doesn't grab the pointer or
/// send keys while you're in the middle of something. Listen-only: it never changes or
/// blocks an event. Events Murmur posts itself carry a marker and don't count.
@MainActor
final class HandsWatch {
    static let shared = HandsWatch()
    /// On every event the agent posts ("MRAG").
    nonisolated static let marker: Int64 = 0x4D524147

    /// When you last used the mouse or keyboard (system uptime, seconds).
    private(set) var lastInput: TimeInterval = 0
    private var tap: CFMachPort?
    private var failed = false

    /// Whether an event is you. Pure, for tests.
    /// Murmur's own shortcuts don't count: Space + ↓ (talking to the agent) and Esc (which stops it anyway).
    /// Modifier keys alone don't count either: Control is the dictation key.
    nonisolated static func isYou(_ type: CGEventType, keyCode: Int64, userData: Int64) -> Bool {
        guard userData == 0 else { return false }
        switch type {
        case .keyDown: return ![49, 125, 53].contains(keyCode)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged,
             .otherMouseDragged, .scrollWheel: return true
        default: return false
        }
    }

    /// Whether you're idle enough for the agent to act: nothing for `quiet` seconds.
    nonisolated static func isIdle(lastInput: TimeInterval, now: TimeInterval, quiet: TimeInterval) -> Bool {
        lastInput <= 0 || now - lastInput >= quiet
    }

    /// Starts listening. False when macOS won't allow it (the agent then acts as before).
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        if failed { return false }
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                DispatchQueue.main.async { MainActor.assumeIsolated { HandsWatch.shared.reenable() } }
            } else if HandsWatch.isYou(type, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                       userData: event.getIntegerValueField(.eventSourceUserData)) {
                let now = ProcessInfo.processInfo.systemUptime
                if Thread.isMainThread { MainActor.assumeIsolated { HandsWatch.shared.lastInput = now } }
                else { DispatchQueue.main.async { MainActor.assumeIsolated { HandsWatch.shared.lastInput = now } } }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                              eventsOfInterest: mask, callback: callback, userInfo: nil) else {
            failed = true
            return false
        }
        tap = created
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, created, 0), .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        return true
    }

    private func reenable() { if let tap { CGEvent.tapEnable(tap: tap, enable: true) } }

    /// Waits until you've let go of the mouse and keyboard for `quiet` seconds, at most `timeout`.
    /// True when it's clear to act.
    func waitUntilIdle(quiet: TimeInterval = 0.6, timeout: TimeInterval = 4) async -> Bool {
        guard start() else { return true }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !Self.isIdle(lastInput: lastInput, now: ProcessInfo.processInfo.systemUptime, quiet: quiet) {
            if ProcessInfo.processInfo.systemUptime >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}

// MARK: Hands

/// Mouse and keyboard, for when there's no better way.
enum AgentInput {
    /// Clicks at a spot in Accessibility coordinates (y down).
    static func click(at point: CGPoint, double: Bool = false) {
        // Your mouse stays yours: it goes back where it was right after the click.
        let yours = CGEvent(source: nil)?.location
        defer { if let yours { CGWarpMouseCursorPosition(yours); CGAssociateMouseAndMouseCursorPosition(1) } }
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = HandsWatch.marker
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        for count in 1...(double ? 2 : 1) {
            let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
            let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
        }
    }

    static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "forwarddelete": 117, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96,
    ]

    /// One chord: "cmd+shift+t". Nil when a key isn't known.
    /// Symbols typed with Shift (US layout).
    static let shifted: [String: CGKeyCode] = [
        "*": 28, "+": 24, "(": 25, ")": 29, "!": 18, "@": 19, "#": 20, "$": 21, "%": 23, "^": 22, "&": 26, "_": 27,
        "?": 44, ":": 41, "\"": 39, "<": 43, ">": 47, "{": 33, "}": 30, "|": 42, "~": 50,
    ]

    static func chord(_ text: String) -> (CGKeyCode, CGEventFlags)? {
        if text == "+" || text.lowercased() == "plus" { return (24, .maskShift) }
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in text.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "option", "opt", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            default:
                guard key == nil else { return nil }
                if let code = keyCodes[part] { key = code }
                else if let code = shifted[part] { key = code; flags.insert(.maskShift) }
                else { return nil }
            }
        }
        return key.map { ($0, flags) }
    }

    /// Murmur's Escape shortcut (stop the job) steps aside while the agent presses Escape itself,
    /// so the key reaches the app instead of stopping the job.
    @MainActor static var escapeShortcut: ((Bool) -> Void)?

    @MainActor static func press(_ code: CGKeyCode, _ flags: CGEventFlags) {
        let escape = code == 53
        if escape { escapeShortcut?(false) }
        defer { if escape { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { escapeShortcut?(true) } } }
        let source = CGEventSource(stateID: .hidSystemState)
        source?.userData = HandsWatch.marker
        let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
        down?.flags = flags; up?.flags = flags
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
    }

    /// Runs AppleScript in its own process, so a hung app can't freeze Murmur. Murmur
    /// is still the app asking, so the Automation permission is Murmur's.
    /// noErr when Murmur may send Apple events to the app, -1743 when the user said no,
    /// -1744 when macOS hasn't asked yet. With ask, macOS shows its dialog and this waits for it.
    nonisolated static func automationPermission(_ bundleID: String, ask: Bool) -> OSStatus {
        var address = AEAddressDesc()
        let made = bundleID.withCString { AECreateDesc(typeApplicationBundleID, $0, strlen($0), &address) }
        guard made == noErr else { return OSStatus(made) }
        defer { AEDisposeDesc(&address) }
        return AEDeterminePermissionToAutomateTarget(&address, typeWildCard, typeWildCard, ask)
    }

    nonisolated static func appleScript(_ source: String, timeout: TimeInterval = 20) async -> (ok: Bool, output: String) {
        await Task.detached(priority: .userInitiated) { runScript(source, timeout: timeout) }.value
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let limit: Int
        init(limit: Int) { self.limit = limit }
        func add(_ chunk: Data) { lock.withLock { if data.count < limit { data.append(chunk) } } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } }
    }

    nonisolated private static func runScript(_ source: String, timeout: TimeInterval) -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        let out = Collected(limit: 200_000), err = Collected(limit: 20_000)
        output.fileHandleForReading.readabilityHandler = { out.add($0.availableData) }
        errors.fileHandleForReading.readabilityHandler = { err.add($0.availableData) }
        do { try process.run() } catch { return (false, "Couldn’t run AppleScript.") }
        input.fileHandleForWriting.write(Data(source.utf8))
        try? input.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            return (false, "The script took longer than \(Int(timeout)) seconds and was stopped.")
        }
        usleep(20_000)
        output.fileHandleForReading.readabilityHandler = nil; errors.fileHandleForReading.readabilityHandler = nil
        let result = out.text, problem = err.text
        return process.terminationStatus == 0 ? (true, result) : (false, problem.isEmpty ? "The script failed." : problem)
    }
}

// MARK: Running the tools

/// Runs what the model asks for, one tool at a time, and tells it what happened.
@MainActor
final class AgentToolbox {
    let reader = ScreenReader()
    /// Asks the user and waits: true when they said yes.
    var confirm: (_ question: String, _ button: String, _ card: String?) async -> Bool = { _, _, _ in false }
    /// "Reading Numbers", "Clicking “Send”": what Murmur is doing right now.
    var activity: (String) -> Void = { _ in }
    /// Shows Murmur's cursor at a spot (AppKit coordinates) with a label, or hides it.
    var pointAt: ((CGPoint, String) -> Void)?
    var clearPointer: (() -> Void)?
    /// Murmur pressed at this spot (AppKit coordinates): the pointer shows a ripple there.
    var pressed: ((CGPoint) -> Void)?
    var updateCard: (_ id: String, _ arguments: [String: Any]) -> Void = { _, _ in }
    /// Types into the focused field; returns the problem, if any.
    var typeText: ((String) async -> String?)?
    /// Waits up to this many seconds for you to stop using the mouse and keyboard. True when clear.
    var waitForHands: (_ timeout: TimeInterval) async -> Bool = { _ in true }
    weak var commands: CommandCenter?
    var captureScreen: () async -> ScreenShot? = {
        guard ScreenGrab.allowed else { return nil }
        return try? await ScreenGrab.capture()
    }

    private var lastShot: ScreenShot?
    /// An OK you just gave covers the action right after it.
    private var approvedUntil = Date.distantPast
    private var queue: Task<Void, Never>?

    /// Apps where Return sends.
    static let chatApps = ["Mail", "Messages", "Slack", "Discord", "WhatsApp", "Telegram", "Microsoft Teams", "Microsoft Outlook",
                           "Signal", "Messenger", "Spark", "Superhuman", "Mimestream", "Beeper"]

    /// One at a time, in the order asked: clicks and typing never interleave.
    func run(_ name: String, _ arguments: [String: Any]) async -> AgentToolResult {
        let previous = queue
        let task = Task { @MainActor () -> AgentToolResult in
            await previous?.value
            guard !Task.isCancelled else { return AgentToolResult(text: "Stopped.", ok: false) }
            return await self.perform(name, arguments)
        }
        queue = Task { _ = await task.value }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func reset() {
        queue?.cancel(); queue = nil
        lastShot.map { try? FileManager.default.removeItem(at: $0.url) }
        lastShot = nil
        approvedUntil = .distantPast
    }

    private func perform(_ name: String, _ arguments: [String: Any]) async -> AgentToolResult {
        RequestTrace.log("tool \(name) \(Self.brief(arguments))")
        let result: AgentToolResult
        switch name {
        case "look": result = await look(screenshot: arguments["screenshot"] as? Bool ?? false, app: arguments["app"] as? String)
        case "open": result = await open(arguments["target"] as? String ?? "", in: arguments["app"] as? String)
        case "click": result = await click(arguments)
        case "type": result = await type(arguments["text"] as? String ?? "", element: arguments["element"] as? Int,
                                         replace: arguments["replace"] as? Bool ?? false)
        case "press_keys": result = await pressKeys(arguments["keys"] as? String ?? "")
        case "applescript": result = await script(arguments["script"] as? String ?? "", about: arguments["about"] as? String ?? "",
                                                  consequential: arguments["consequential"] as? Bool ?? false)
        case "murmur": result = await command(arguments["command"] as? String ?? "")
        case "card": result = card(arguments)
        case "ask_user": result = await ask(arguments)
        case "scroll": result = await scroll(arguments)
        case "wait":
            let seconds = min(5, max(0.2, (arguments["seconds"] as? NSNumber)?.doubleValue ?? 1))
            try? await Task.sleep(for: .seconds(seconds))
            result = AgentToolResult(text: "Waited \(seconds) s.")
        default: result = AgentToolResult(text: "There's no tool called \(name).", ok: false)
        }
        RequestTrace.log("  → \(result.ok ? "" : "PROBLEM ")\(result.text.prefix(220).replacingOccurrences(of: "\n", with: " ⏎ "))")
        return result
    }

    static func brief(_ arguments: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])) ?? Data()
        return String(String(decoding: data, as: UTF8.self).prefix(300))
    }

    // MARK: look

    private func look(screenshot: Bool, app name: String?) async -> AgentToolResult {
        guard AXIsProcessTrusted() else {
            return AgentToolResult(text: "Murmur needs Accessibility permission to read the screen. Tell the user to turn it on in System Settings → Privacy & Security → Accessibility.", ok: false)
        }
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        let front = NSWorkspace.shared.frontmostApplication
        var target = front
        if let name, !name.isEmpty {
            let wanted = name.lowercased()
            target = running.first { ($0.localizedName ?? "").lowercased() == wanted }
                ?? running.first { ($0.localizedName ?? "").lowercased().contains(wanted) }
            guard target != nil else { return AgentToolResult(text: "\(name) isn't open. Open it first.", ok: false) }
        }
        guard let target else { return AgentToolResult(text: "No app is in front.", ok: false) }
        activity("Reading \(target.localizedName ?? "the screen")")
        var text = reader.read(target)
        let others = running.compactMap(\.localizedName).filter { $0 != target.localizedName }
        text += "\n\nIn front: \(front?.localizedName ?? "nothing"). Also open: \(others.prefix(20).joined(separator: ", "))."
        var image: String?
        if screenshot || reader.nodes.count < 6, target.processIdentifier == front?.processIdentifier {
            if let old = lastShot { try? FileManager.default.removeItem(at: old.url) }
            lastShot = await captureScreen()
            if let shot = lastShot, let data = try? Data(contentsOf: shot.url) {
                image = "data:image/jpeg;base64," + data.base64EncodedString()
                text += "\nScreenshot attached: \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) pixels."
            } else if screenshot {
                text += "\nNo screenshot: Murmur doesn't have Screen Recording permission."
            }
        }
        return AgentToolResult(text: text, image: image)
    }

    /// What's in front right now, read before the model starts, so it can act on its first step
    /// instead of spending a round trip on look. The numbers work with click and type.
    func glance() -> String? {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let others = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != front.processIdentifier
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .compactMap(\.localizedName)
        let screen = reader.read(front, maxLines: 120, maxCharacters: 5_000)
        return screen + "\n\nAlso open: \(others.prefix(20).joined(separator: ", "))."
    }

    // MARK: open

    private func open(_ target: String, in appName: String? = nil) async -> AgentToolResult {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return AgentToolResult(text: "Say what to open.", ok: false) }
        activity("Opening \(Self.displayName(target, app: appName))")
        var url: URL?
        if target.hasPrefix("/") || target.hasPrefix("~") {
            let path = (target as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return AgentToolResult(text: "There's nothing at \(target).", ok: false) }
            url = URL(fileURLWithPath: path)
        } else {
            url = Self.webAddress(target)
        }
        if let url {
            let wanted = appName?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".app", with: "") ?? ""
            if !wanted.isEmpty, let app = commands?.apps.first(where: { $0.name.lowercased() == wanted.lowercased() }) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                do {
                    _ = try await NSWorkspace.shared.open([url], withApplicationAt: app.url, configuration: configuration)
                    return await settled("Opened \(target) in \(app.name).", page: !url.isFileURL)
                } catch { return AgentToolResult(text: "\(app.name) couldn't open \(target).", ok: false) }
            }
            guard NSWorkspace.shared.open(url) else { return AgentToolResult(text: "Nothing on this Mac opens \(target).", ok: false) }
            return await settled("Opened \(url.isFileURL ? target : url.absoluteString).", page: !url.isFileURL)
        }
        guard let commands else { return AgentToolResult(text: "Murmur is closing.", ok: false) }
        let wanted = target.lowercased().replacingOccurrences(of: ".app", with: "")
        let apps: [AppEntry] = commands.apps
        let names: [String] = apps.map { $0.name.lowercased() }
        var index: Int? = names.firstIndex(of: wanted)
        if index == nil { index = names.firstIndex { $0.hasPrefix(wanted) } }
        if index == nil { index = names.firstIndex { $0.contains(wanted) } }
        if let index {
            let app = apps[index]
            if let problem = await commands.perform(.openApp(app)) { return AgentToolResult(text: problem, ok: false) }
            return await settled("\(app.name) is open and in front.", page: false)
        }
        return await command("open \(target)")
    }

    /// After opening something: let it come up, then show what's there, so the model can go on
    /// without spending a step on look.
    /// Waits only as long as the new window takes: reads it every 150 ms until what's there stops
    /// growing (a page that has loaded), at most 2.5 s, then hands back what's on screen.
    private func settled(_ note: String, page: Bool) async -> AgentToolResult {
        try? await Task.sleep(for: .milliseconds(page ? 350 : 200))
        guard AXIsProcessTrusted() else { return AgentToolResult(text: note) }
        let started = Date()
        var screen = "", count = -1, steady = 0
        while Date().timeIntervalSince(started) < 2.5 {
            guard let front = NSWorkspace.shared.frontmostApplication else { break }
            screen = reader.read(front, maxLines: 160, maxCharacters: 7_000)
            let now = reader.nodes.count
            steady = now == count ? steady + 1 : 0
            count = now
            if now >= (page ? 12 : 4), steady >= 1 { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return AgentToolResult(text: note + "\n\nScreen now:\n" + screen)
    }

    /// What the pill says is being opened: "X", "YouTube", "Wi-Fi settings", "Report.pdf", not an address.
    static func displayName(_ target: String, app: String? = nil) -> String {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("x-apple.systempreferences") { return "Settings" }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") { return (trimmed as NSString).lastPathComponent }
        guard let url = webAddress(trimmed), var host = url.host?.lowercased() else { return trimmed }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let known = ["x.com": "X", "twitter.com": "X", "youtube.com": "YouTube", "github.com": "GitHub", "linkedin.com": "LinkedIn",
                     "gmail.com": "Gmail", "mail.google.com": "Gmail", "docs.google.com": "Google Docs", "chatgpt.com": "ChatGPT",
                     "reddit.com": "Reddit", "instagram.com": "Instagram", "facebook.com": "Facebook", "amazon.com": "Amazon",
                     "netflix.com": "Netflix", "spotify.com": "Spotify", "open.spotify.com": "Spotify", "wikipedia.org": "Wikipedia",
                     "en.wikipedia.org": "Wikipedia", "google.com": "Google", "news.ycombinator.com": "Hacker News", "claude.ai": "Claude"]
        if let name = known[host] { return name }
        let parts = host.split(separator: ".")
        let name = parts.count >= 2 ? String(parts[parts.count - 2]) : host
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func webAddress(_ text: String) -> URL? {
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           ["http", "https", "mailto", "x-apple.systempreferences", "maps", "facetime", "music"].contains(scheme) { return url }
        guard !text.contains(" "), text.contains("."), let last = text.split(separator: ".").last, last.count >= 2,
              last.allSatisfy(\.isLetter) else { return nil }
        return URL(string: "https://" + text)
    }

    // MARK: click

    private func click(_ arguments: [String: Any]) async -> AgentToolResult {
        guard AXIsProcessTrusted() else { return AgentToolResult(text: "Murmur needs Accessibility permission to click.", ok: false) }
        let label = (arguments["label"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let double = arguments["double"] as? Bool ?? false
        var spot: CGPoint?            // Accessibility coordinates
        var node: ScreenReader.Node?
        if let number = arguments["element"] as? Int {
            guard let found = reader.nodes[number] else { return AgentToolResult(text: "There's no element \(number). Look again.", ok: false) }
            node = found
            guard let frame = ScreenReader.frame(found.element) ?? found.frame else {
                return AgentToolResult(text: "Element \(number) is gone. Look again.", ok: false)
            }
            spot = CGPoint(x: frame.midX, y: frame.midY)
        } else if let x = (arguments["x"] as? NSNumber)?.doubleValue, let y = (arguments["y"] as? NSNumber)?.doubleValue {
            guard let shot = lastShot else { return AgentToolResult(text: "Take a screenshot with look first.", ok: false) }
            spot = ScreenClick.global(ScreenPoint.map(x: x, y: y, imageSize: shot.pixelSize, screenFrame: shot.screenFrame))
        }
        guard let spot else { return AgentToolResult(text: "Say which element to click.", ok: false) }
        // What's really there, read before Murmur's own pointer covers the spot: a click by
        // position is checked against the control under it, not only the label the model gave.
        let hit = node.map(\.element) ?? AXHands.element(at: spot)
        let target = hit.flatMap { AXHands.actionable(from: $0) }
        let seen = target?.labels ?? hit.map { AXHands.labels(around: $0) } ?? []
        let name = [label, node?.label ?? "", target?.label ?? ""].first { !$0.isEmpty } ?? "that"
        if ([label, node?.label ?? ""] + seen).contains(where: ScreenClick.isRisky) {
            guard await approve("Click “\(name)”?", button: "Click") else {
                return AgentToolResult(text: "The user said not to click “\(name)”.", ok: false)
            }
        }
        activity("Clicking “\(name)”")
        let appKitSpot = ScreenClick.global(spot)
        pointAt?(appKitSpot, name)
        try? await Task.sleep(for: .milliseconds(380))
        // Through Accessibility first: your pointer stays where it is.
        if let target, !double, AXHands.perform(target) {
            pressed?(appKitSpot)
            return AgentToolResult(text: target.plan == .focus ? "Clicked into “\(name)”; it has the text cursor." : "Pressed “\(name)”.")
        }
        // A real click moves your pointer for a moment: not while you're using it.
        guard await handsFree() else { return Self.busyHands("click “\(name)”") }
        if let node { NSRunningApplication(processIdentifier: node.pid)?.activate() }
        pressed?(appKitSpot)
        AgentInput.click(at: spot, double: double)
        try? await Task.sleep(for: .milliseconds(120))
        return AgentToolResult(text: "Clicked “\(name)”. Look again to see what changed.")
    }

    // MARK: scroll

    private func scroll(_ arguments: [String: Any]) async -> AgentToolResult {
        guard AXIsProcessTrusted() else { return AgentToolResult(text: "Murmur needs Accessibility permission to scroll.", ok: false) }
        let up = (arguments["direction"] as? String ?? "down").lowercased().hasPrefix("u")
        let amount: QuickAction.Amount
        switch (arguments["amount"] as? String ?? "normal").lowercased() {
        case "bit", "little", "small": amount = .bit
        case "page": amount = .page
        case "lot", "far", "more": amount = .lot
        case "top", "bottom", "end", "edge": amount = .edge
        default: amount = .normal
        }
        guard let window = Scroller.frontWindow() else { return AgentToolResult(text: "There's no window in front to scroll.", ok: false) }
        activity(up ? "Scrolling up" : "Scrolling down")
        if amount == .edge {
            AgentInput.press(up ? 126 : 125, .maskCommand)
        } else {
            var area = window.frame
            if let number = arguments["element"] as? Int, let node = reader.nodes[number],
               let frame = ScreenReader.frame(node.element) ?? node.frame { area = frame }
            guard await handsFree() else { return Self.busyHands("scroll") }
            let pixels = Scroller.distance(amount, windowHeight: area.height)
            await Scroller.scroll(up ? -pixels : pixels, at: CGPoint(x: area.midX, y: area.midY), inside: area)
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard let front = NSWorkspace.shared.frontmostApplication else { return AgentToolResult(text: "Scrolled.") }
        return AgentToolResult(text: "Scrolled \(up ? "up" : "down").\n\nScreen now:\n" + reader.read(front, maxLines: 160, maxCharacters: 7_000))
    }

    /// Waits for you to let go of the mouse and keyboard before Murmur uses them. True when clear.
    private func handsFree() async -> Bool {
        if await waitForHands(0) { return true }
        activity("Waiting for you to let go of the mouse")
        return await waitForHands(4)
    }

    static func busyHands(_ what: String) -> AgentToolResult {
        AgentToolResult(text: "The user is using the mouse or keyboard, so Murmur didn't \(what). Wait a moment and try again, or use a way that doesn't need the pointer (a numbered button from look, applescript, or a murmur command).", ok: false)
    }

    // MARK: typing

    private func type(_ text: String, element: Int?, replace: Bool) async -> AgentToolResult {
        guard !text.isEmpty else { return AgentToolResult(text: "Nothing to type.", ok: false) }
        guard AXIsProcessTrusted() else { return AgentToolResult(text: "Murmur needs Accessibility permission to type.", ok: false) }
        if let element {
            guard let node = reader.nodes[element] else { return AgentToolResult(text: "There's no element \(element). Look again.", ok: false) }
            NSRunningApplication(processIdentifier: node.pid)?.activate()
            let focused = AXUIElementSetAttributeValue(node.element, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            if let frame = ScreenReader.frame(node.element) ?? node.frame {
                pointAt?(ScreenClick.global(CGPoint(x: frame.midX, y: frame.midY)), "Typing")
                if !focused || node.role == "AXCell" { AgentInput.click(at: CGPoint(x: frame.midX, y: frame.midY)) }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        // Typing goes where the text cursor is: not while you're typing or clicking somewhere yourself.
        guard await handsFree() else { return Self.busyHands("type") }
        activity("Typing")
        if replace, let (code, flags) = AgentInput.chord("cmd+a") {
            AgentInput.press(code, flags)
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard let typeText else { return AgentToolResult(text: "Typing isn't available.", ok: false) }
        if let problem = await typeText(text) {
            // Pasted, but the app doesn't report text changes (Calculator, many web pages): usually fine.
            if problem.contains("didn’t confirm") || problem.contains("didn't confirm") {
                return AgentToolResult(text: "Pasted \(text.count) characters; this app doesn't confirm typing, so look if it matters.")
            }
            return AgentToolResult(text: problem, ok: false)
        }
        return AgentToolResult(text: "Typed \(text.count) characters.")
    }

    private func pressKeys(_ keys: String) async -> AgentToolResult {
        let chords = keys.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !chords.isEmpty, chords.count <= 20 else { return AgentToolResult(text: "Give one to twenty keys.", ok: false) }
        var parsed: [(CGKeyCode, CGEventFlags)] = []
        for chord in chords {
            guard let key = AgentInput.chord(chord) else { return AgentToolResult(text: "Unknown key “\(chord)”.", ok: false) }
            parsed.append(key)
        }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let sends = parsed.contains { $0.0 == 36 } && Self.chatApps.contains(front)
        if sends {
            guard await approve("Press Return in \(front)? It may send.", button: "Send") else {
                return AgentToolResult(text: "The user said not to press Return.", ok: false)
            }
        }
        guard await handsFree() else { return Self.busyHands("press \(keys)") }
        activity("Pressing \(keys)")
        for (code, flags) in parsed {
            AgentInput.press(code, flags)
            try? await Task.sleep(for: .milliseconds(70))
        }
        return AgentToolResult(text: "Pressed \(keys) in \(front.isEmpty ? "the app in front" : front).")
    }

    // MARK: AppleScript

    static func scriptLooksConsequential(_ script: String) -> Bool {
        let lower = " " + script.lowercased() + " "
        return [" send ", " send\n", "delete ", " to trash", "empty trash", "move ", " remove ", "make new outgoing", "reply ",
                "forward ", "restart", "shut down", "log out", "erase "].contains { lower.contains($0) }
    }

    private func script(_ source: String, about: String, consequential: Bool) async -> AgentToolResult {
        guard !source.isEmpty else { return AgentToolResult(text: "No script.", ok: false) }
        let lower = source.lowercased()
        if lower.contains("do shell script") || lower.contains("run script") || lower.contains("osascript") {
            return AgentToolResult(text: "Shell commands aren't allowed. Use apps' own AppleScript.", ok: false)
        }
        if consequential || Self.scriptLooksConsequential(source) {
            let what = about.isEmpty ? "Run this in the app?" : about
            guard await approve(what.hasSuffix("?") ? what : what + "?", button: "Do it") else {
                return AgentToolResult(text: "The user said no.", ok: false)
            }
        }
        let app = Self.target(of: source)
        if let app, let problem = await allowedToControl(app) { return AgentToolResult(text: problem, ok: false) }
        activity(app.map { "Working in \($0)" } ?? (about.isEmpty ? "Working" : about))
        let (ok, output) = await AgentInput.appleScript(source)
        if !ok, output.contains("-1743") || output.lowercased().contains("not authorized") {
            return AgentToolResult(text: "macOS hasn't let Murmur control \(app ?? "that app") yet. Tell the user to allow it in System Settings → Privacy & Security → Automation.", ok: false)
        }
        return AgentToolResult(text: ok ? (output.isEmpty ? "Done." : String(output.prefix(8000))) : "AppleScript error: \(output.prefix(600))", ok: ok)
    }

    /// macOS asks once before Murmur may script an app. Ask now, say so on screen, and wait for the
    /// answer, instead of letting a script hang behind a dialog nobody has noticed.
    private func allowedToControl(_ name: String) async -> String? {
        guard name != "System Events", let app = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").caseInsensitiveCompare(name) == .orderedSame }), let bundleID = app.bundleIdentifier else { return nil }
        let denied = "macOS hasn't let Murmur control \(name). Tell the user to turn it on in System Settings → Privacy & Security → Automation → Murmur."
        // Both checks can wait on the other app or on a dialog, so neither may hold the main thread.
        // No answer in time from the first means: just run the script, which has its own limit.
        switch await Self.answer(within: 2, { AgentInput.automationPermission(bundleID, ask: false) }) {
        case -1743: return denied
        case -1744:
            activity("Click Allow so Murmur can use \(name)")
            let answer = await Self.answer(within: 60) { AgentInput.automationPermission(bundleID, ask: true) }
            if answer == noErr { return nil }
            return answer == nil ? "macOS is still asking whether Murmur may control \(name). Tell the user to click Allow in that dialog." : denied
        default: return nil
        }
    }

    /// Runs a call that may block on its own thread. Returns nil when it takes too long, leaving it behind:
    /// a task group can't do this, since it waits for every child, even one that never returns.
    nonisolated static func answer(within seconds: TimeInterval, _ work: @escaping @Sendable () -> OSStatus) async -> OSStatus? {
        let once = OneAnswer()
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread { let value = work(); if once.claim() { continuation.resume(returning: value) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    private final class OneAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false
        func claim() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
    }

    /// The app a script talks to: `tell application "Numbers"`.
    static func target(of script: String) -> String? {
        guard let range = script.range(of: "tell application \"") else { return nil }
        let rest = script[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    // MARK: Murmur's own commands

    private func command(_ text: String) async -> AgentToolResult {
        guard let commands else { return AgentToolResult(text: "Murmur is closing.", ok: false) }
        activity(text.prefix(1).uppercased() + text.dropFirst())
        let outcome = await commands.runForAgent(text) { [weak self] title in
            await self?.approve("\(title)?", button: "Do it") ?? false
        }
        return AgentToolResult(text: outcome.text, ok: outcome.ok)
    }

    // MARK: Cards and asking

    private func card(_ arguments: [String: Any]) -> AgentToolResult {
        guard let id = arguments["id"] as? String, !id.isEmpty else { return AgentToolResult(text: "A card needs an id.", ok: false) }
        updateCard(id, arguments)
        return AgentToolResult(text: "Card “\(id)” is on screen.")
    }

    private func ask(_ arguments: [String: Any]) async -> AgentToolResult {
        let question = arguments["question"] as? String ?? "OK?"
        let button = (arguments["button"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(18)) } ?? "Yes"
        let yes = await confirm(question, button, arguments["card"] as? String)
        if yes { approvedUntil = Date().addingTimeInterval(45) }
        return AgentToolResult(text: yes ? "approved" : "declined", ok: true)
    }

    /// Asks unless the user just said yes to this.
    private func approve(_ question: String, button: String) async -> Bool {
        if Date() < approvedUntil { approvedUntil = .distantPast; return true }
        return await confirm(question, button, nil)
    }
}
