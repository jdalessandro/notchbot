import Foundation
import Testing

@testable import NotchbotCore

@Suite struct LineageTests {
    func record(_ id: String, parent: String? = nil, title: String? = nil, cli: [String]? = nil) -> SessionLineage.Record {
        .init(id: id, cliIds: cli ?? ["cli-\(id)"], title: title ?? "Title \(id)", parentId: parent)
    }

    @Test func parsesTheFieldsLineageNeeds() throws {
        let json =
            #"{"sessionId":"local_b","cliSessionId":"b2","priorCliSessionIds":["b1"],"title":"Child","spawnedFrom":{"sessionId":"local_a","title":"task"},"extra":[1]}"#
        let r = try #require(SessionLineage.Record.parse(Data(json.utf8)))
        #expect(r == .init(id: "local_b", cliIds: ["b2", "b1"], title: "Child", parentId: "local_a"))
        #expect(SessionLineage.Record.parse(Data(#"{"sessionId":"local_b"}"#.utf8)) == nil)
        #expect(SessionLineage.Record.parse(Data("not json".utf8)) == nil)
    }

    @Test func grandchildrenJoinTheRootsGroup() {
        let l = SessionLineage.resolve([
            record("a"), record("b", parent: "a"), record("c", parent: "b", cli: ["c2", "c1"]), record("lone"),
        ])
        #expect(l["cli-a"] == .init(group: "a", title: "Title a", isRoot: true))
        #expect(l["cli-b"] == .init(group: "a", title: "Title a", isRoot: false))
        #expect(l["c1"] == l["cli-b"] && l["c2"] == l["cli-b"])
        #expect(l["cli-lone"] == nil)
    }

    @Test func aMissingParentOrACycleLeavesSessionsUngrouped() {
        #expect(SessionLineage.resolve([record("b", parent: "gone")]).isEmpty)
        let loop = SessionLineage.resolve([record("a", parent: "b"), record("b", parent: "a")])
        #expect(loop.values.allSatisfy { !$0.title.isEmpty })  // terminates
    }

    /// Sessions "a" (parent), "b" and "c" (spawned from it) and "x" (unrelated), all working.
    func family(parentRunning: Bool) -> SessionStore {
        var s = SessionStore()
        for (i, sid) in ["c", "x", "b", "a"].enumerated() where parentRunning || sid != "a" {
            _ = s.apply(ev("UserPromptSubmit", sid: sid, t: Double(10 - i)) { $0.prompt = "go" })
        }
        let child = SessionLineage(group: "g", title: "Overall goal", isRoot: false)
        s.setLineage(["a": .init(group: "g", title: "Overall goal", isRoot: true), "b": child, "c": child])
        return s
    }

    @Test func spawnedSessionsFollowTheirParent() {
        let st = NotchActivityState.make(sessions: family(parentRunning: true).active, quota: nil, maxHeight: 900)
        #expect(st.rows.map(\.id) == ["a", "c", "b", "x"])
        #expect(st.rows.map(\.child) == [false, true, true, false])
        #expect(st.rows.allSatisfy { $0.groupTitle == nil }, "the parent's card names the group")
    }

    @Test func withoutAParentCardTheGroupIsTitledOncePerPage() {
        let sessions = family(parentRunning: false).active
        let tall = NotchActivityState.make(sessions: sessions, quota: nil, maxHeight: 900)
        #expect(tall.rows.map(\.id) == ["c", "b", "x"])
        #expect(tall.rows.map(\.groupTitle) == ["Overall goal", nil, nil])
        let short = NotchActivityState.make(sessions: sessions, quota: nil, maxHeight: 0, page: 1)
        #expect(short.pages == 3 && short.rows.map(\.groupTitle) == ["Overall goal"])
    }

    @Test func aRequestFromASpawnedSessionNamesItsParent() {
        var s = family(parentRunning: true)
        _ = s.apply(
            ev("PermissionRequest", sid: "b", expectsReply: true) {
                $0.toolName = "Bash"; $0.toolInput = .object(["command": .string("ls")])
            })
        #expect(NotchActivityState.make(sessions: s.active, quota: nil).prompt?.parent == "Overall goal")
    }

    @Test func tallerScreensFitMoreAndTheByteBudgetStillHolds() {
        var s = SessionStore()
        let huge = String(repeating: "é", count: 2_000)
        for i in 0..<20 {
            _ = s.apply(ev("UserPromptSubmit", sid: "s\(i)") { $0.prompt = huge })
            _ = s.apply(ev("Stop", sid: "s\(i)") { $0.lastAssistantMessage = huge })
        }
        s.setLineage(
            Dictionary(uniqueKeysWithValues: (0..<20).map { ("s\($0)", SessionLineage(group: "g\($0)", title: huge, isRoot: false)) }))
        let short = NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: 300)
        let tall = NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: 5_000)
        #expect(short.rows.count >= 1 && tall.rows.count > short.rows.count)
        #expect(tall.encodedSize < NotchActivityState.byteBudget)
        let ids = (0..<tall.pages).flatMap {
            NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: 5_000, page: $0).rows.map(\.id)
        }
        #expect(ids.count == 20 && Set(ids).count == 20)
    }

    @Test func aWideEncodingQuestionAndATreeStayWithinTheByteBudget() throws {
        let wide = String(repeating: "漢/", count: 400)
        let opts = (1...4).map { #"{"label":"\#($0)\#(wide)","description":"\#(wide)"}"# }.joined(separator: ",")
        let input = try JSONDecoder().decode(
            JSONValue.self, from: Data(#"{"questions":[{"question":"\#(wide)","options":[\#(opts)]}]}"#.utf8))
        var s = SessionStore()
        _ = s.apply(ev("UserPromptSubmit", sid: "tree") { $0.prompt = "go" })
        for i in 0..<12 {
            _ = s.apply(
                ev("SubagentStart", sid: "tree") {
                    $0.agentId = "a\(i)"; $0.agentType = wide
                })
        }
        _ = s.apply(
            ev("PermissionRequest", sid: "q", expectsReply: true) {
                $0.toolName = "AskUserQuestion"; $0.toolInput = input
            })
        let st = NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: 900, focus: "tree")
        #expect(st.encodedSize <= NotchActivityState.byteBudget)
        #expect(st.prompt?.choices.count == 4, "every choice stays answerable")
        // Pages after the question card don't carry it, so it doesn't count against their rows.
        for i in 0..<8 { _ = s.apply(ev("UserPromptSubmit", sid: "w\(i)") { $0.prompt = "go" }) }
        let first = NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: 900)
        let second = NotchActivityState.make(sessions: s.active, quota: nil, maxHeight: 900, page: 1)
        #expect(second.prompt == nil && second.rows.count >= 4)
        #expect(first.encodedSize <= NotchActivityState.byteBudget && second.encodedSize <= NotchActivityState.byteBudget)
    }
}
