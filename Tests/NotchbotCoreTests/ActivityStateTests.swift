import Foundation
import Testing

@testable import NotchbotCore

@Suite struct ActivityStateTests {
    /// A screen budget that holds exactly three session cards at the default scale.
    let threeCards = IslandLayout.chrome(scale: 1) + 3 * (IslandLayout.card(scale: 1, action: false) + IslandLayout.spacing)

    func store(_ build: (inout SessionStore) -> Void) -> SessionStore {
        var s = SessionStore()
        build(&s)
        return s
    }

    @Test func emptyStoreIsIdle() {
        let st = NotchActivityState.make(sessions: [], quota: nil)
        #expect(st.phase == .idle && st.rows.isEmpty && st.prompt == nil)
    }

    @Test func idleStateKeepsLimitsAndResets() {
        let reset = Date().addingTimeInterval(3_600)
        let quota = QuotaState(fiveHour: QuotaWindow(usedPercent: 40, resetsAt: reset), sevenDay: QuotaWindow(usedPercent: 17))
        let st = NotchActivityState.make(sessions: [], quota: quota)
        #expect(st.fiveHour == 0.4 && st.fiveHourReset == reset && st.weekly == 0.17 && st.weeklyReset == nil)
    }

    @Test func workingSessionsSummarize() {
        let s = store {
            _ = $0.apply(ev("UserPromptSubmit", sid: "a") { $0.prompt = "go" })
            _ = $0.apply(ev("UserPromptSubmit", sid: "b") { $0.prompt = "go" })
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        #expect(st.phase == .working && st.headline == "2 working" && st.rows.count == 2)
        #expect(st.rows.allSatisfy { $0.kind == .working && $0.since != nil })
    }

    @Test func approvalCarriesRequestIdAndCommand() throws {
        let s = store {
            _ = $0.apply(ev("UserPromptSubmit", sid: "a") { $0.prompt = "go" })
            _ = $0.apply(
                ev("PermissionRequest", sid: "a", expectsReply: true) {
                    $0.toolName = "Bash"; $0.toolInput = .object(["command": .string("rm -rf build")])
                })
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        let ap = try #require(st.prompt)
        #expect(st.phase == .needsYou && st.needsYou == 1 && st.rows.isEmpty, "the featured session is not repeated as a row")
        #expect(ap.sessionId == "a" && ap.tool == "Bash" && ap.text.contains("rm -rf build") && !ap.isQuestion && ap.canAnswer)
        #expect(s.sessions["a"]?.isAnswerable(requestId: ap.requestId) == true)
    }

    @Test func staleRequestIdIsNotAnswerable() throws {
        let s = store {
            _ = $0.apply(
                ev("PermissionRequest", sid: "a", expectsReply: true) {
                    $0.toolName = "Bash"; $0.toolInput = .object(["command": .string("ls")])
                })
        }
        let session = try #require(s.sessions["a"])
        #expect(!session.isAnswerable(requestId: UUID().uuidString))
        #expect(!session.isAnswerable(requestId: "garbage"))
    }

    @Test func questionsAreNotApprovals() throws {
        let q = try JSONDecoder().decode(
            JSONValue.self, from: Data(#"{"questions":[{"question":"Ship it?","options":[{"label":"Yes"}]}]}"#.utf8))
        let s = store {
            _ = $0.apply(
                ev("PermissionRequest", sid: "a", expectsReply: true) {
                    $0.toolName = "AskUserQuestion"; $0.toolInput = q
                })
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        let p = try #require(st.prompt)
        #expect(p.isQuestion && p.text == "Ship it?" && p.options == ["Yes"] && p.moreQuestions == 0)
    }

    @Test func secondRequestIsAnswerableInline() throws {
        let s = store { st in
            for sid in ["a", "b"] {
                _ = st.apply(
                    ev("PermissionRequest", sid: sid, expectsReply: true) {
                        $0.toolName = "Bash"; $0.toolInput = .object(["command": .string("ls")])
                    })
            }
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        let row = try #require(st.rows.first)
        #expect(st.prompt != nil && row.kind == .approval && row.id != st.prompt?.sessionId)
        #expect(s.sessions[row.id]?.isAnswerable(requestId: row.requestId ?? "") == true)
    }

    @Test func reviewDetailIsPlainText() throws {
        let s = store {
            _ = $0.apply(ev("UserPromptSubmit", sid: "a") { $0.prompt = "go" })
            _ = $0.apply(ev("Stop", sid: "a") { $0.lastAssistantMessage = "Merged **main** into [PR 2](https://x.y/2)" })
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        #expect(st.rows.first?.kind == .review && st.rows.first?.detail == "Merged main into PR 2")
    }

    @Test func overflowIsCountedAndQuotaPassesThrough() {
        let s = store { st in
            for i in 0..<6 { _ = st.apply(ev("UserPromptSubmit", sid: "s\(i)") { $0.prompt = "go" }) }
        }
        let quota = QuotaState(fiveHour: QuotaWindow(usedPercent: 82), sevenDay: QuotaWindow(usedPercent: 12))
        let st = NotchActivityState.make(sessions: s.active, quota: quota, maxHeight: threeCards)
        #expect(st.rows.count == 3 && st.more == 3)
        #expect(st.pages == 2 && st.page == 0)
        #expect(st.fiveHour == 0.82 && st.weekly == 0.12)
    }

    @Test func pagesShowEverySessionOnceAndWrap() {
        let s = store { st in
            for i in 0..<5 { _ = st.apply(ev("UserPromptSubmit", sid: "s\(i)") { $0.prompt = "go" }) }
        }
        func make(_ page: Int) -> NotchActivityState {
            NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: threeCards, page: page)
        }
        let n = make(0).pages
        #expect(n == 2)
        let pages = (0..<n).map(make)
        #expect(pages.map(\.page) == Array(0..<n))
        let ids = pages.flatMap { $0.rows.map(\.id) }
        #expect(ids.count == 5 && Set(ids).count == 5, "every session on exactly one page")
        #expect(make(n).page == 0)
        #expect(make(-1).page == n - 1)
    }

    @Test func stateStaysWithinTheByteBudgetEvenWithHugeText() {
        let huge = String(repeating: "x", count: 5_000)
        let s = store { st in
            for i in 0..<10 {
                _ = st.apply(ev("UserPromptSubmit", sid: "s\(i)") { $0.prompt = huge })
                _ = st.apply(
                    ev("PermissionRequest", sid: "s\(i)", expectsReply: true) {
                        $0.toolName = String(repeating: "T", count: 200); $0.toolInput = .object(["command": .string(huge)])
                    })
            }
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        #expect(st.encodedSize < NotchActivityState.byteBudget)
    }

    @Test func roundTripsThroughCodable() throws {
        let s = store { _ = $0.apply(ev("UserPromptSubmit", sid: "a") { $0.prompt = "go" }) }
        let st = NotchActivityState.make(sessions: s.active, quota: nil)
        let back = try JSONDecoder().decode(NotchActivityState.self, from: JSONEncoder().encode(st))
        #expect(back == st)
    }

    func approval(_ sid: String) -> (inout SessionStore) -> Void {
        { st in
            _ = st.apply(ev("UserPromptSubmit", sid: sid) { $0.prompt = "go" })
            _ = st.apply(
                ev("PermissionRequest", sid: sid, expectsReply: true) {
                    $0.toolName = "Bash"; $0.toolInput = .object(["command": .string("ls")])
                })
        }
    }

    @Test func limitsNoteAndHooksFlagPassThroughAndStayOutOfTheWayByDefault() throws {
        let plain = NotchActivityState.make(sessions: [], quota: nil)
        #expect(plain.limitsNote == nil && !plain.hooksMissing && plain.limitsUnknown)
        let st = NotchActivityState.make(sessions: [], quota: nil, limitsNote: .failed, hooksInstalled: false)
        #expect(st.limitsNote == .failed && st.hooksMissing)
        let back = try JSONDecoder().decode(NotchActivityState.self, from: JSONEncoder().encode(st))
        #expect(back == st)
        // nil notes are omitted from the payload.
        #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("limitsNote"))
    }

    @Test func newFieldsKeepTheBudget() {
        let huge = String(repeating: "x", count: 5_000)
        let s = store { st in
            for i in 0..<10 {
                _ = st.apply(ev("UserPromptSubmit", sid: "s\(i)") { $0.prompt = huge })
                approval("s\(i)")(&st)
            }
        }
        let st = NotchActivityState.make(sessions: s.active, quota: nil, limitsNote: .refreshing, hooksInstalled: false)
        #expect(st.encodedSize < NotchActivityState.byteBudget)
    }

    /// A session with `n` subagents whose names and tool details are far longer than the island can show.
    func sessionWithSubagents(_ n: Int, asking: Bool = false) -> SessionStore {
        let huge = String(repeating: "x", count: 500)
        return store { st in
            _ = st.apply(ev("UserPromptSubmit", sid: "tree") { $0.prompt = huge })
            for i in 0..<n {
                _ = st.apply(
                    ev("PreToolUse", sid: "tree") {
                        $0.toolName = "Task"; $0.toolInput = .object(["description": .string(huge)])
                    })
                _ = st.apply(
                    ev("SubagentStart", sid: "tree") {
                        $0.agentId = "a\(i)"; $0.agentType = String(repeating: "T", count: 80)
                    })
                _ = st.apply(
                    ev("PreToolUse", sid: "tree") {
                        $0.agentId = "a\(i)"; $0.agentType = "Explore"; $0.toolName = String(repeating: "G", count: 90)
                        $0.toolInput = .object(["pattern": .string(huge)])
                    })
            }
            if asking {
                _ = st.apply(
                    ev("PermissionRequest", sid: "tree", expectsReply: true) {
                        $0.agentId = "a\(n - 1)"; $0.agentType = "Explore"; $0.toolName = "Bash"
                        $0.toolInput = .object(["command": .string(huge)])
                    })
            }
        }
    }

    @Test func focusedTreeIsCappedAndStaysWithinTheByteBudget() {
        for asking in [false, true] {
            let s = sessionWithSubagents(40, asking: asking)
            let st = NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: asking ? 400 : 900, focus: "tree")
            let f = try! #require(st.focus)
            let cap = f.lines.count
            #expect(cap >= 3 && cap <= IslandLayout.maxTreeLines && f.lines.first?.name == "Main")
            #expect(asking ? cap < IslandLayout.maxTreeLines : cap == IslandLayout.maxTreeLines)
            #expect(f.more == 40 - (cap - 1) && f.total == 40 && f.running == 40)
            #expect(f.lines.allSatisfy { $0.name.count <= 16 && $0.detail.count <= 44 })
            #expect(st.rows.isEmpty, "the tree replaces the session rows")
            #expect(st.encodedSize < NotchActivityState.byteBudget)
        }
    }

    @Test func aSubagentWaitingOnYouLeadsTheTreeAndIsAmber() {
        let s = sessionWithSubagents(10, asking: true)
        let f = try! #require(NotchActivityState.make(sessions: s.active, quota: nil, focus: "tree").focus)
        #expect(f.lines[0].state == .running, "the main agent isn't the one waiting")
        #expect(f.lines[1].state == .waiting && f.lines[1].detail.hasPrefix("Needs approval"))
        #expect(f.lines.dropFirst(2).allSatisfy { $0.state == .running })
    }

    @Test func treeListsRunningBeforeDoneAndLabelsEachLine() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let s = store { st in
            _ = st.apply(ev("UserPromptSubmit", sid: "t", t: 0) { $0.prompt = "go" })
            _ = st.apply(
                ev("SubagentStart", sid: "t", t: 1) {
                    $0.agentId = "d"; $0.agentType = "Plan"
                })
            _ = st.apply(
                ev("SubagentStop", sid: "t", t: 5) {
                    $0.agentId = "d"; $0.lastAssistantMessage = "Planned"
                })
            _ = st.apply(
                ev("SubagentStart", sid: "t", t: 6) {
                    $0.agentId = "r"; $0.agentType = "Explore"
                })
            _ = st.apply(
                ev("PreToolUse", sid: "t", t: 7) {
                    $0.agentId = "r"; $0.agentType = "Explore"; $0.toolName = "Grep"; $0.toolInput = .object(["pattern": .string("login")])
                })
        }
        let f = try! #require(NotchActivityState.make(sessions: s.active, quota: nil, focus: "t").focus)
        #expect(f.lines.map(\.name) == ["Main", "Explore", "Plan"])
        #expect(f.lines.map(\.state) == [.running, .running, .done])
        let running = f.lines[1]
        let label = running.accessibilityLabel(now: (running.since ?? t0).addingTimeInterval(42))
        #expect(label.hasPrefix("Explore subagent, running, Grep") && label.hasSuffix("42 seconds"))
        #expect(f.lines[2].accessibilityLabel().contains("Plan subagent, done, Planned"))
    }

    @Test func focusFallsBackToTheListWhenThereIsNothingToShow() {
        let s = store { _ = $0.apply(ev("UserPromptSubmit", sid: "a") { $0.prompt = "go" }) }
        #expect(NotchActivityState.make(sessions: s.active, quota: nil, focus: "a").focus == nil, "no subagents")
        #expect(NotchActivityState.make(sessions: s.active, quota: nil, focus: "gone").focus == nil)
        #expect(NotchActivityState.make(sessions: s.active, quota: nil, focus: "a").rows.count == 1)
    }
}
