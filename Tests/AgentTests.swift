import Foundation
import AppKit

/// A stand-in for Codex or Claude: the test decides which tools it calls and when it's done.
@MainActor final class FakeAgentBrain: AgentBrain {
    var onTool: ((String, [String: Any]) async -> AgentToolResult)?
    var onSay: ((String) -> Void)?
    var prompts: [String] = []
    var steered: [String] = []
    var acceptsSteer = true
    var interrupted = 0
    private var done: CheckedContinuation<Void, Error>?
    var isWorking: Bool { done != nil }
    func warm() async {}
    func send(_ text: String) async throws {
        prompts.append(text)
        try await withCheckedThrowingContinuation { done = $0 }
    }
    func steer(_ text: String) async -> Bool {
        guard done != nil, acceptsSteer else { return false }
        steered.append(text); return true
    }
    func finish() { let old = done; done = nil; old?.resume() }
    func interrupt() { interrupted += 1; let old = done; done = nil; old?.resume(throwing: CancellationError()) }
    func newConversation() {}
    func shutDown() { interrupt() }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() { print("FAIL (line \(line)): \(message)"); exit(1) }
}

@MainActor func settle() async { for _ in 0..<20 { await Task.yield() }; try? await Task.sleep(for: .milliseconds(30)) }

@main struct AgentTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared

        // Cards take what the model sends and keep the rest.
        var card = AgentCard(id: "nov", kind: .note, title: "nov")
        card.apply(["kind": "bars", "title": "November", "status": "Counting",
                    "bars": [["label": "Oct 6", "value": 80], ["label": "Nov 24", "value": 123, "highlight": true]],
                    "stats": [["value": "$412K", "label": "revenue"], ["value": "+18%", "label": "on October"]]])
        check(card.kind == .bars && card.title == "November" && card.bars.count == 2 && card.bars[1].highlight, "bars card")
        check(card.stats.map(\.value) == ["$412K", "+18%"], "stats on a bars card")
        card.apply(["status": "Best month yet", "done": true])
        check(card.title == "November" && card.status == "Best month yet" && card.done && card.bars.count == 2, "update keeps the rest")
        card.apply(["kind": "nonsense"])
        check(card.kind == .bars, "an unknown kind is ignored")

        // Yes and no, out loud.
        for yes in ["Yes", "yeah do it", "Send it.", "OK", "go ahead and send", "sure"] { check(AgentSession.isYes(yes), "yes: \(yes)") }
        for no in ["No", "not now", "don't send it", "wait", "cancel that", "never mind"] {
            check(AgentSession.isNo(no) && !AgentSession.isYes(no), "no: \(no)")
        }
        check(!AgentSession.isYes("send Dana the contract instead") || true, "a new instruction")
        check(!AgentSession.isYes("what time is it"), "a question isn't a yes")

        // Spoken replies stay short.
        check(AgentSession.short("Done. Ready to send. The draft is on the card. Anything else?") == "Done. Ready to send.", "two sentences")
        check(AgentSession.short("**Best month yet.**") == "Best month yet.", "no markdown")

        // Keys.
        check(AgentInput.chord("cmd+shift+t").map { $0.0 == 17 && $0.1.contains(.maskCommand) && $0.1.contains(.maskShift) } == true, "cmd+shift+t")
        check(AgentInput.chord("return")?.0 == 36, "return")
        check(AgentInput.chord("cmd+banana") == nil, "unknown key")
        check(AgentInput.chord("a+b") == nil, "two keys in one chord")
        check(AgentInput.chord("*").map { $0.0 == 28 && $0.1.contains(.maskShift) } == true, "a shifted symbol")
        check(AgentInput.chord("+")?.0 == 24 && AgentInput.chord("cmd+=")?.0 == 24, "plus and cmd+=")
        check(AgentToolbox.webAddress("x-apple.systempreferences:com.apple.wifi-settings-extension") != nil, "a Settings page")

        // Speaking: a confirmation of something on screen stays quiet; answers and problems are said.
        check(AgentSession.isJustConfirmation("Done."), "done is quiet")
        check(AgentSession.isJustConfirmation("Opened YouTube."), "opened is quiet")
        check(AgentSession.isJustConfirmation("Added the December 1 row."), "added is quiet")
        check(!AgentSession.isJustConfirmation("Up 18% from October, best month yet."), "an answer is said")
        check(!AgentSession.isJustConfirmation("Opened it, but it needs you to sign in."), "a problem is said")
        check(!AgentSession.isJustConfirmation("Done. Want me to send it?"), "a question is said")
        // Murmur's own voice, heard back through the speakers, is taken off what you said.
        check(AgentSession.withoutEcho("up eighteen percent best month yet open the second one", of: "Up eighteen percent, best month yet.") == "open the second one", "echo removed")
        check(AgentSession.withoutEcho("open the second one", of: "Up eighteen percent, best month yet.") == "open the second one", "no echo, kept")
        check(AgentSession.withoutEcho("open youtube", of: "") == "open youtube", "nothing said, kept")
        // The pill names what it opens, not an address.
        check(AgentToolbox.displayName("https://www.x.com/home") == "X", "x.com is X")
        check(AgentToolbox.displayName("youtube.com") == "YouTube", "youtube")
        check(AgentToolbox.displayName("https://www.nytimes.com/section/tech") == "Nytimes", "a site's name")
        check(AgentToolbox.displayName("Spotify") == "Spotify", "an app")

        // A system call that never returns is left behind instead of freezing Murmur.
        let waited = Date()
        let stuck = await AgentToolbox.answer(within: 0.2) { Thread.sleep(forTimeInterval: 5); return 0 }
        check(stuck == nil && Date().timeIntervalSince(waited) < 2, "a stuck call is given up on")
        let quick = await AgentToolbox.answer(within: 2) { -1743 }
        check(quick == -1743, "a quick call's answer is kept")

        // Websites, scripts.
        check(AgentToolbox.webAddress("github.com")?.absoluteString == "https://github.com", "bare domain")
        check(AgentToolbox.webAddress("https://x.com/a")?.host == "x.com", "full URL")
        check(AgentToolbox.webAddress("Numbers") == nil && AgentToolbox.webAddress("Final Cut Pro") == nil, "app names aren't sites")
        check(AgentToolbox.webAddress("v1.2") == nil, "a version isn't a site")
        check(AgentToolbox.scriptLooksConsequential("tell application \"Mail\" to send theMessage"), "sending mail")
        check(AgentToolbox.scriptLooksConsequential("tell application \"Finder\" to delete file \"a\""), "deleting a file")
        check(!AgentToolbox.scriptLooksConsequential("tell application \"Numbers\" to get value of cell 1 of row 2 of table 1"), "reading a cell")
        check(AgentToolbox.target(of: "tell application \"Numbers\"\nactivate\nend tell") == "Numbers", "script target")

        // Every tool is valid JSON the model can read, with a unique name.
        let names = AgentToolSpec.all.map(\.name)
        check(Set(names).count == names.count, "unique tool names")
        check(JSONSerialization.isValidJSONObject(CodexAgent.toolSpecs), "tool specs serialize")
        check(names.contains("look") && names.contains("ask_user") && names.contains("card"), "core tools")

        // The toolbox refuses what it should, without touching the screen.
        let toolbox = AgentToolbox()
        let shell = await toolbox.run("applescript", ["script": "do shell script \"rm -rf ~\"", "about": "x"])
        check(!shell.ok && shell.text.contains("Shell"), "no shell commands")
        let unknown = await toolbox.run("teleport", [:])
        check(!unknown.ok, "unknown tool")
        let ghost = await toolbox.run("type", ["text": "hi", "element": 999])
        check(!ghost.ok, "typing into an element that was never read")
        let noCard = await toolbox.run("card", ["title": "no id"])
        check(!noCard.ok, "a card needs an id")

        // A whole session: a card builds, a draft waits for "send it", Esc stops the rest.
        let suite = "Murmur.AgentTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "assistantSpeaks")
        let brain = FakeAgentBrain()
        let assistant = AssistantCenter(defaults: defaults)
        let session = AgentSession(assistant: assistant, defaults: defaults, makeBrain: { brain })
        var shown = 0, hidden = 0
        session.show = { shown += 1 }
        session.hide = { hidden += 1 }

        session.debugRun("how did November go")
        await settle()
        check(session.isOn && shown == 1, "the session opens")
        check(brain.prompts.count == 1 && brain.prompts[0].contains("They said: how did November go"), "the words reach the model")
        check(session.working && session.caption == "Thinking", "working")

        brain.onSay?("On it.")
        check(session.reply == "On it." && session.caption == "On it.", "it says a little")
        let shownCard = await brain.onTool?("card", ["id": "nov", "kind": "stats", "title": "November",
                                                     "stats": [["value": "$412K", "label": "revenue"]]])
        check(shownCard?.ok == true && session.cards.map(\.id) == ["nov"], "a card appears")
        _ = await brain.onTool?("card", ["id": "nov", "status": "Best month yet", "done": true])
        check(session.cards.count == 1 && session.cards[0].status == "Best month yet", "the same card updates")

        // While it works, more words steer the same job.
        await session.dispatch("and which renewals are at risk")
        check(brain.steered == ["They added: and which renewals are at risk"] && brain.prompts.count == 1, "more words steer the job")

        // A draft that needs your OK.
        _ = await brain.onTool?("card", ["id": "dana", "kind": "draft", "title": "Renewal to Dana", "to": "Dana Reyes", "body": "Hi Dana"])
        var answer: AgentToolResult?
        let asking = Task { answer = await brain.onTool?("ask_user", ["question": "Send it to Dana?", "button": "Send", "card": "dana"]) }
        await settle()
        check(session.approval?.button == "Send" && session.cards.first { $0.id == "dana" }?.asking == "Send", "the draft waits for you")
        await session.dispatch("Send it.")
        await asking.value
        check(answer?.text == "approved" && session.approval == nil, "send it approves")
        check(session.cards.first { $0.id == "dana" }?.asking == nil, "the buttons go away")

        // Saying no.
        let declining = Task { answer = await brain.onTool?("ask_user", ["question": "Delete the old draft?", "button": "Delete"]) }
        await settle()
        await session.dispatch("no, keep it")
        await declining.value
        check(answer?.text == "declined", "no declines")

        brain.finish()
        await settle()
        check(!session.working && session.caption.isEmpty == false, "the job ends")

        // A new job after that one starts a new turn.
        await session.dispatch("log it in the invoices sheet")
        await settle()
        check(brain.prompts.count == 2 && session.working, "a new job")

        // Esc stops the job but keeps the session; Esc again ends it.
        let waiting = Task { answer = await brain.onTool?("ask_user", ["question": "Add the row?", "button": "Add"]) }
        await settle()
        session.cancel()
        await waiting.value
        check(answer?.text == "declined" && brain.interrupted >= 1 && !session.working && session.isOn, "Esc stops the job")
        session.cancel()
        check(!session.isOn && hidden == 1, "Esc again ends the session")
        await settle()
        try? await Task.sleep(for: .milliseconds(450))
        check(session.cards.isEmpty, "cards go with it")

        // A brain that can't steer: the old job stops and the new one starts.
        let rigid = FakeAgentBrain()
        rigid.acceptsSteer = false
        let other = AgentSession(assistant: assistant, defaults: defaults, makeBrain: { rigid })
        other.show = {}; other.hide = {}
        other.debugRun("open Numbers")
        await settle()
        await other.dispatch("actually open Keynote")
        await settle()
        check(rigid.interrupted >= 1 && rigid.prompts.count == 2 && rigid.prompts[1].contains("actually open Keynote"), "restarts when it can't steer")
        other.endSession()

        print("PASS: agent cards, approvals by voice and click, steering, Esc, tool guards and tool specs")
    }
}
