import Foundation
import XCTest
@testable import AskDroidKit

private func rhLine(_ object: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return String(data: data, encoding: .utf8)!
}

private func rhWrite(_ lines: [String], trailingNewline: Bool = true) -> (url: URL, dir: URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AskDroidRH-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("sess.jsonl")
    let body = lines.joined(separator: "\n") + (trailingNewline ? "\n" : "")
    try! body.write(to: url, atomically: true, encoding: .utf8)
    return (url, dir)
}

private func piHeader(_ cwd: String = "/tmp/ws") -> String {
    rhLine(["type": "session", "version": 3, "id": "sess-1", "timestamp": "2025-01-01T00:00:00.000Z", "cwd": cwd])
}

private func piMsg(_ id: String, _ parent: String?, _ message: [String: Any], ts: String = "2025-01-01T00:00:02.000Z") -> String {
    var obj: [String: Any] = ["type": "message", "id": id, "timestamp": ts, "message": message]
    obj["parentId"] = parent ?? NSNull()
    return rhLine(obj)
}

private func piUser(_ id: String, _ parent: String?, _ text: String, ts: String = "2025-01-01T00:00:01.000Z") -> String {
    piMsg(id, parent, ["role": "user", "content": [["type": "text", "text": text]]], ts: ts)
}

private func piAssistant(_ id: String, _ parent: String?, _ text: String, stop: String = "stop", extra: [String: Any] = [:]) -> String {
    var message: [String: Any] = ["role": "assistant", "content": [["type": "text", "text": text]], "stopReason": stop]
    for (k, v) in extra { message[k] = v }
    return piMsg(id, parent, message)
}

final class PiRestoredHistoryTests: XCTestCase {
    private func hydrate(_ lines: [String], limits: HydrationLimits = .default, trailingNewline: Bool = true) -> RestoredHistoryResult? {
        let (url, dir) = rhWrite(lines, trailingNewline: trailingNewline)
        defer { try? FileManager.default.removeItem(at: dir) }
        return RestoredHistory.hydratePi(url: url, limits: limits)
    }

    func testT1LinearMultiTurn() throws {
        let e2 = piMsg("e2", "e1", [
            "role": "assistant",
            "content": [
                ["type": "thinking", "thinking": "SECRET_THINKING", "thinkingSignature": "SIG"] as [String: Any],
                ["type": "text", "text": "Hi "] as [String: Any],
                ["type": "text", "text": "there"] as [String: Any],
                ["type": "toolCall", "name": "read", "arguments": ["path": "/tmp/a.txt"]] as [String: Any]
            ],
            "model": "m1", "provider": "p", "stopReason": "toolUse",
            "usage": ["inputTokens": 10, "outputTokens": 5] as [String: Any]
        ])
        let e3 = piMsg("e3", "e2", ["role": "toolResult", "content": [["type": "text", "text": "FILE_BODY_SECRET"]] as [[String: Any]], "isError": false])
        let e4 = piAssistant("e4", "e3", "Done", extra: ["model": "m1", "provider": "p", "usage": ["inputTokens": 20, "outputTokens": 2] as [String: Any]])
        let result = hydrate([piHeader(), piUser("e1", nil, "Hello\nworld"), e2, e3, e4])
        let turn = try XCTUnwrap(result?.turns.first)
        XCTAssertEqual(result?.turns.count, 1)
        XCTAssertEqual(turn.question, "Hello\nworld")
        XCTAssertEqual(turn.answer, "Hi \n\nthere\n\nDone")
        XCTAssertEqual(turn.thinking, "")
        XCTAssertEqual(turn.log, ["Reading files… /tmp/a.txt"])
        XCTAssertEqual(turn.tokenSummary, "20 in · 2 out")
        XCTAssertEqual(turn.status, .completed)
        XCTAssertEqual(turn.model, "p/m1")
        XCTAssertEqual(turn.entryTimestamp?.timeIntervalSince1970, 1735689601)
        XCTAssertFalse("\(turn)".contains("SECRET"))
        XCTAssertFalse("\(turn)".contains("FILE_BODY"))
    }

    func testT2StringAndReminderStripping() throws {
        let e1 = piMsg("e1", nil, ["role": "user", "content": "plain string question"])
        let e2 = piAssistant("e2", "e1", "a1")
        let e3 = piMsg("e3", "e2", ["role": "user", "content": [["type": "text", "text": "<system-reminder>injected</system-reminder>"], ["type": "text", "text": "real\nquestion"]] as [[String: Any]]])
        let e4 = piAssistant("e4", "e3", "a2")
        let result = hydrate([piHeader(), e1, e2, e3, e4])
        XCTAssertEqual(result?.turns.map(\.question), ["plain string question", "real\nquestion"])
        XCTAssertFalse("\(result?.turns ?? [])".contains("injected"))
    }

    func testT3BranchedTreeLeafPathOnly() throws {
        let lines = [
            piHeader(),
            piUser("a1", nil, "root q"),
            piAssistant("a2", "a1", "root a"),
            piUser("b1", "a2", "branch B q"),
            piAssistant("b2", "b1", "branch B a"),
            piUser("c1", "a2", "branch C q"),
            piAssistant("c2", "c1", "branch C a")
        ]
        let result = hydrate(lines)
        XCTAssertEqual(result?.turns.map(\.question), ["root q", "branch C q"])
    }

    func testT3BrokenParentStopsWalk() throws {
        let lines = [
            piHeader(),
            piUser("a1", nil, "root q"),
            piAssistant("a2", "a1", "root a"),
            piUser("z1", "missing", "orphan q")
        ]
        let result = hydrate(lines)
        XCTAssertEqual(result?.turns.map(\.question), ["orphan q"])
    }

    private func compactionLine(_ id: String, _ parent: String?, firstKept: String, tokens: Int, summary: String) -> String {
        rhLine(["type": "compaction", "id": id, "parentId": parent ?? NSNull(), "timestamp": "2025-01-01T00:00:03.000Z", "summary": summary, "firstKeptEntryId": firstKept, "tokensBefore": tokens])
    }

    func testT4CompactionLatestWins() throws {
        let lines = [
            piHeader(),
            piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1"),
            piUser("u2", "a1", "q2"), piAssistant("a2", "u2", "ans2"),
            compactionLine("k1", "a2", firstKept: "u2", tokens: 999, summary: "OLD"),
            piUser("u3", "k1", "q3"), piAssistant("a3", "u3", "ans3"),
            compactionLine("k2", "a3", firstKept: "u3", tokens: 12345, summary: "SUMMARY2"),
            piUser("u4", "k2", "q4"), piAssistant("a4", "u4", "ans4")
        ]
        let result = hydrate(lines)
        let turns = try XCTUnwrap(result?.turns)
        XCTAssertEqual(turns.count, 3)
        XCTAssertEqual(turns[0].kind, .sessionBreak)
        XCTAssertEqual(turns[0].question, "Context compacted — 12345 tokens summarized")
        XCTAssertEqual(turns[0].helpText, "SUMMARY2")
        XCTAssertEqual(turns.map(\.question).dropFirst(), ["q3", "q4"])
        XCTAssertFalse("\(turns)".contains("OLD"))
        XCTAssertFalse("\(turns)".contains("999"))
    }

    func testT4CompactionOlderInsideRetainedIgnored() throws {
        let lines = [
            piHeader(),
            piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1"),
            compactionLine("kOld", "a1", firstKept: "u1", tokens: 111, summary: "SUMOLD"),
            piUser("u2", "kOld", "q2"), piAssistant("a2", "u2", "ans2"),
            compactionLine("kNew", "a2", firstKept: "u1", tokens: 222, summary: "SUMNEW"),
            piUser("u3", "kNew", "q3"), piAssistant("a3", "u3", "ans3")
        ]
        let result = hydrate(lines)
        let turns = try XCTUnwrap(result?.turns)
        XCTAssertEqual(turns.filter { $0.kind == .sessionBreak }.count, 1)
        XCTAssertEqual(turns[0].question, "Context compacted — 222 tokens summarized")
        XCTAssertTrue(turns.contains { $0.question == "q1" })
        XCTAssertTrue(turns.contains { $0.question == "q2" })
    }

    func testT4CompactionMissingFirstKeptAndRetainNone() throws {
        let missing = [
            piHeader(),
            piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1"),
            compactionLine("k1", "a1", firstKept: "nonexistent", tokens: 5, summary: "S"),
            piUser("u2", "k1", "q2"), piAssistant("a2", "u2", "ans2")
        ]
        let r1 = hydrate(missing)
        XCTAssertEqual(r1?.turns.map(\.question), ["Context compacted — 5 tokens summarized", "q2"])
        let retainNone = [
            piHeader(),
            piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1"),
            compactionLine("k1", "a1", firstKept: "k1", tokens: 7, summary: "S"),
            piUser("u2", "k1", "q2"), piAssistant("a2", "u2", "ans2")
        ]
        let r2 = hydrate(retainNone)
        XCTAssertEqual(r2?.turns.map(\.question), ["Context compacted — 7 tokens summarized", "q2"])
    }

    func testT5ContextEditIgnoredForDisplay() throws {
        let edit = rhLine(["type": "context_edit", "id": "ce1", "parentId": "a1", "targetId": "a1", "replacement": NSNull()])
        let lines = [
            piHeader(),
            piUser("u1", nil, "q1"),
            piAssistant("a1", "u1", "original answer"),
            edit,
            piUser("u2", "ce1", "q2"), piAssistant("a2", "u2", "ans2")
        ]
        let result = hydrate(lines)
        XCTAssertEqual(result?.turns.first?.answer, "original answer")
    }

    func testT6RolesAndBash() throws {
        let sys = piMsg("s0", nil, ["role": "system", "content": "PROMPT"])
        let customHidden = rhLine(["type": "custom_message", "id": "cm1", "parentId": "a1", "display": false, "content": "hidden custom"])
        let customShown = rhLine(["type": "custom_message", "id": "cm2", "parentId": "cm1", "display": true, "content": "shown custom"])
        let customRole = piMsg("cr1", "cm2", ["role": "custom", "display": true, "content": "custom role text"])
        let bash1 = piMsg("b1", "cr1", ["role": "bashExecution", "command": "make test\nVERBOSE=1", "output": "SECRET_OUTPUT", "exitCode": 2])
        let bash2 = piMsg("b2", "b1", ["role": "bashExecution", "command": "ls", "exitCode": 0])
        let unknown = rhLine(["type": "future_thing", "id": "f1", "parentId": "b2"])
        let lines = [
            piHeader(), sys,
            piUser("u1", "s0", "q1"), piAssistant("a1", "u1", "ans1"),
            customHidden, customShown, customRole, bash1, bash2, unknown,
            piUser("u2", "f1", "q2"), piAssistant("a2", "u2", "ans2")
        ]
        let result = hydrate(lines)
        let turns = try XCTUnwrap(result?.turns)
        XCTAssertEqual(turns.map(\.question), ["q1", "q2"])
        let dump = "\(turns)"
        XCTAssertFalse(dump.contains("PROMPT"))
        XCTAssertFalse(dump.contains("hidden custom"))
        XCTAssertFalse(dump.contains("SECRET_OUTPUT"))
        let turn1 = turns[0]
        XCTAssertTrue(turn1.log.contains("shown custom"), "\(turn1.log)")
        XCTAssertTrue(turn1.log.contains("custom role text"), "\(turn1.log)")
        XCTAssertTrue(turn1.log.contains("Bash: make test VERBOSE=1"), "\(turn1.log)")
        XCTAssertTrue(turn1.log.contains("Bash exited with code 2"), "\(turn1.log)")
    }

    func testT6OrphanToolResultAndSpans() throws {
        let orphan = piMsg("t0", nil, ["role": "toolResult", "content": "err", "isError": true])
        let lines = [piHeader(), orphan, piUser("u1", "t0", "q1"), piAssistant("a1", "u1", "ans1")]
        let result = hydrate(lines)
        XCTAssertEqual(result?.turns.first?.log.first, "Tool execution error")
        let onlyOrphan = hydrate([piHeader(), orphan])
        XCTAssertEqual(onlyOrphan?.turns.count, 0)
        XCTAssertNotNil(onlyOrphan)
    }

    func testT6OrphanAssistantAndUserOnlyAndFailed() throws {
        let orphanA = piAssistant("a0", nil, "preamble")
        let r1 = hydrate([piHeader(), orphanA])
        XCTAssertEqual(r1?.turns.first?.question, "")
        XCTAssertEqual(r1?.turns.first?.answer, "preamble")
        let userOnly = hydrate([piHeader(), piUser("u1", nil, "solo q")])
        XCTAssertEqual(userOnly?.turns.first?.status, .completed)
        XCTAssertEqual(userOnly?.turns.first?.answer, "")
        let failed = hydrate([piHeader(), piUser("u1", nil, "q"), piAssistant("a1", "u1", "partial", stop: "error", extra: ["errorMessage": "provider blew up"])])
        XCTAssertEqual(failed?.turns.first?.status, .failed)
        XCTAssertEqual(failed?.turns.first?.errorMessage, "provider blew up")
        let aborted = hydrate([piHeader(), piUser("u1", nil, "q"), piAssistant("a1", "u1", "partial", stop: "aborted")])
        XCTAssertEqual(aborted?.turns.first?.status, .failed)
        XCTAssertEqual(aborted?.turns.first?.errorMessage, "Pi aborted this turn")
    }

    func testT7V1Migration() throws {
        let header = rhLine(["type": "session", "id": "sess-v1", "cwd": "/tmp/ws"])
        func rawMsg(_ role: String, _ text: String) -> String {
            let message: [String: Any] = ["role": role, "content": [["type": "text", "text": text]]]
            return rhLine(["type": "message", "message": message])
        }
        let compaction = rhLine(["type": "compaction", "summary": "S1", "firstKeptEntryIndex": 1, "tokensBefore": 42])
        let lines = [header, rawMsg("user", "old q"), rawMsg("assistant", "old a"), compaction, rawMsg("user", "new q"), rawMsg("assistant", "new a")]
        let result = hydrate(lines)
        XCTAssertEqual(result?.turns.map(\.question), ["Context compacted — 42 tokens summarized", "old q", "new q"])
    }

    func testT7HookMessageByVersion() throws {
        func hookFile(_ version: Int) -> [String] {
            [
                rhLine(["type": "session", "version": version, "id": "s", "cwd": "/tmp/ws"]),
                piUser("u1", nil, "q1"),
                piMsg("h1", "u1", ["role": "hookMessage", "display": true, "content": "hook text"]),
                piAssistant("a1", "h1", "ans1")
            ]
        }
        let v2 = hydrate(hookFile(2))
        XCTAssertTrue(v2?.turns.first?.log.contains("hook text") == true, "\(v2?.turns.first?.log ?? [])")
        let v3 = hydrate(hookFile(3))
        XCTAssertFalse("\(v3?.turns ?? [])".contains("hook text"))
        XCTAssertGreaterThanOrEqual(v3?.stats.unknownRoles ?? 0, 1)
    }

    func testT7MalformedAndMissingTrailingNewline() throws {
        let lines = [piHeader(), "", "   ", "{not json", piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1")]
        let result = hydrate(lines, trailingNewline: false)
        XCTAssertEqual(result?.turns.count, 1)
        XCTAssertEqual(result?.stats.malformedLines, 1)
        XCTAssertEqual(result?.stats.blankLines, 2)
    }

    func testT7RejectedFilesReturnNil() throws {
        XCTAssertNil(hydrate([rhLine(["type": "foreign"])]))
        XCTAssertNil(hydrate([rhLine(["type": "session", "version": 3])]))
        XCTAssertNil(hydrate([rhLine(["type": "session", "version": 4, "id": "x"])]))
        XCTAssertNil(hydrate([]))
        let (url, dir) = rhWrite([piHeader()])
        defer { try? FileManager.default.removeItem(at: dir) }
        let headerOnly = RestoredHistory.hydratePi(url: url)
        XCTAssertNotNil(headerOnly)
        XCTAssertEqual(headerOnly?.turns.count, 0)
        XCTAssertNil(RestoredHistory.hydratePi(url: dir.appendingPathComponent("missing.jsonl")))
    }

    func testT7DuplicateIdLastWinsAndCycleTerminates() throws {
        let dup = hydrate([
            piHeader(),
            piUser("u1", nil, "q1"),
            piAssistant("x", "u1", "first"),
            piUser("u2", "x", "q2"),
            piAssistant("x", "u2", "second")
        ])
        XCTAssertEqual(dup?.turns.map(\.question), ["q2"])
        XCTAssertEqual(dup?.turns.first?.answer, "second")
        let cycleLines = [
            piHeader(),
            piUser("x1", "x2", "cycle q"),
            piAssistant("x2", "x1", "cycle a")
        ]
        let cycle = hydrate(cycleLines)
        XCTAssertEqual(cycle?.turns.first?.question, "cycle q")
    }

    func testT8Caps() throws {
        var many: [String] = [piHeader(), piUser("u1", nil, "start")]
        var parent = "u1"
        let filler = String(repeating: "y", count: 1000)
        for i in 0..<9000 {
            let id = "pad\(i)"
            many.append(rhLine(["type": "future_pad", "id": id, "parentId": parent, "data": filler]))
            parent = id
        }
        many.append(piAssistant("aEnd", parent, "final answer"))
        let big = hydrate(many)
        XCTAssertTrue(big?.turns.contains { $0.answer == "final answer" } == true)

        var limits = HydrationLimits.default
        limits.maxLineBytes = 1024
        let oversized = hydrate([piHeader(), piUser("u1", nil, String(repeating: "z", count: 2000)), piAssistant("a1", "u1", "ans")], limits: limits)
        XCTAssertEqual(oversized?.stats.oversizedLines, 2, "counted once per pass (index + projection)")
        XCTAssertEqual(oversized?.turns.first?.question, "")

        var answerLimits = HydrationLimits.default
        answerLimits.maxAnswerChars = 1000
        let longAnswer = hydrate([piHeader(), piUser("u1", nil, "q"), piAssistant("a1", "u1", String(repeating: "w", count: 2000))], limits: answerLimits)
        let ans = try XCTUnwrap(longAnswer?.turns.first?.answer)
        XCTAssertEqual(ans.count, 1000 + "…[truncated]".count)
        XCTAssertTrue(ans.hasSuffix("…[truncated]"))
        XCTAssertGreaterThanOrEqual(longAnswer?.stats.truncatedFields ?? 0, 1)
    }

    func testT8DefaultsPinned() {
        XCTAssertEqual(HydrationLimits.default.maxLineBytes, 32 * 1024 * 1024)
        XCTAssertEqual(HydrationLimits.default.maxSnapshotBytes, 128 * 1024 * 1024)
    }

    func testT8SnapshotBoundIgnoresAppendedBytes() throws {
        let lines = [piHeader(), piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1")]
        let (url, dir) = rhWrite(lines)
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try XCTUnwrap(SessionSnapshot.capture(url: url))
        let extra = [piUser("u2", "a1", "q2"), piAssistant("a2", "u2", "ans2")]
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((extra.joined(separator: "\n") + "\n").utf8))
        try handle.close()
        let result = RestoredHistory.hydratePi(snapshot: snapshot)
        XCTAssertEqual(result?.turns.map(\.question), ["q1"])
    }

    func testT8LogCap() throws {
        let toolBlocks = (0..<45).map { i in ["type": "toolCall", "name": "read", "arguments": ["path": "/tmp/a\(i).txt"]] as [String: Any] }
        var content = toolBlocks
        content.append(["type": "image", "data": "QUJD"] as [String: Any])
        let e2 = piMsg("e2", "e1", ["role": "assistant", "content": content, "stopReason": "toolUse"])
        let result = hydrate([piHeader(), piUser("e1", nil, "q"), e2])
        let turn = try XCTUnwrap(result?.turns.first)
        XCTAssertEqual(turn.log.count, 41)
        XCTAssertEqual(turn.log[39], "[1 image(s) omitted on restore]")
        XCTAssertEqual(turn.log[40], "+6 more tool calls")
        XCTAssertEqual(turn.answer, "(tool calls only)")
    }

    func testT9ImagesCountedNotRetained() throws {
        let userLine = piMsg("e1", nil, ["role": "user", "content": [["type": "text", "text": "look"], ["type": "image", "data": String(repeating: "QUJD", count: 50)], ["type": "image", "data": String(repeating: "QUJD", count: 50)]] as [[String: Any]]])
        let asstLine = piMsg("e2", "e1", ["role": "assistant", "content": [["type": "text", "text": "seen"], ["type": "image", "data": "QUJD"]] as [[String: Any]]])
        let result = hydrate([piHeader(), userLine, asstLine])
        let turn = try XCTUnwrap(result?.turns.first)
        XCTAssertEqual(turn.imageCount, 3)
        XCTAssertEqual(turn.log.last, "[3 image(s) omitted on restore]")
        XCTAssertFalse("\(turn)".contains("QUJD"))
    }

    func testT8TruncatedSnapshotReturnsNil() throws {
        let lines = [piHeader(), piUser("u1", nil, "q1"), piAssistant("a1", "u1", "ans1")]
        let (url, dir) = rhWrite(lines)
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try XCTUnwrap(SessionSnapshot.capture(url: url))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: snapshot.byteLength / 2)
        try handle.close()
        XCTAssertNil(RestoredHistory.hydratePi(snapshot: snapshot))
    }

    func testAssistantSystemReminderBlocksPreserved() throws {
        let e2 = piMsg("e2", "e1", ["role": "assistant", "content": [["type": "text", "text": "<system-reminder>note</system-reminder>"], ["type": "text", "text": "answer"]] as [[String: Any]], "stopReason": "stop"]) 
        let result = hydrate([piHeader(), piUser("e1", nil, "q"), e2])
        XCTAssertEqual(result?.turns.first?.answer, "<system-reminder>note</system-reminder>\n\nanswer")
    }
}

final class DroidRestoredHistoryTests: XCTestCase {
    private func droidHeader(cwd: String = "/tmp/ws") -> String {
        rhLine(["type": "session_start", "id": "x", "cwd": cwd])
    }

    private func droidMsg(_ role: String, _ content: Any, visibility: String? = nil) -> String {
        var message: [String: Any] = ["role": role, "content": content as Any]
        if let visibility { message["visibility"] = visibility }
        return rhLine(["type": "message", "message": message])
    }

    private func droidText(_ text: String) -> [[String: String]] {
        [["type": "text", "text": text]]
    }

    private func hydrateDroid(lines: [String], cwd: String = "/tmp/ws", limits: HydrationLimits = .default, trailingNewline: Bool = true) -> RestoredHistoryResult? {
        let (url, dir) = rhWrite(lines, trailingNewline: trailingNewline)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let snapshot = SessionSnapshot.capture(url: url, limits: limits) else { return nil }
        return RestoredHistory.hydrateDroid(snapshot: snapshot, expectedCwd: cwd, limits: limits)
    }

    func testD1MultiTurnPairingRawJoin() throws {
        let lines = [
            droidHeader(),
            droidMsg("user", droidText("q1"), visibility: "both"),
            droidMsg("assistant", [["type": "text", "text": "a1"], ["type": "text", "text": "para2"]] as [[String: Any]]),
            droidMsg("user", droidText("q2")),
            droidMsg("assistant", droidText("a2"))
        ]
        let result = hydrateDroid(lines: lines)
        let turns = try XCTUnwrap(result?.turns)
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns[0].answer, "a1\n\npara2")
        XCTAssertEqual(turns.map(\.question), ["q1", "q2"])
    }

    func testD2VisibilityFiltering() throws {
        let lines = [
            droidHeader(),
            droidMsg("user", droidText("keep"), visibility: "both"),
            droidMsg("assistant", droidText("hidden a"), visibility: "llm_only"),
            droidMsg("user", droidText("keep2")),
            droidMsg("assistant", droidText("shown")),
            droidMsg("user", droidText("drop2"), visibility: "user_only")
        ]
        let result = hydrateDroid(lines: lines)
        XCTAssertEqual(result?.turns.map(\.question), ["keep", "keep2"])
        XCTAssertEqual(result?.turns.first?.answer, "")
        XCTAssertEqual(result?.turns.last?.answer, "shown")
    }

    func testD3StringContentAndReminders() throws {
        let whole = hydrateDroid(lines: [
            droidHeader(),
            droidMsg("user", "<system-reminder>whole</system-reminder>"),
            droidMsg("user", "line1\nline2")
        ])
        XCTAssertEqual(whole?.turns.map(\.question), ["", "line1\nline2"])
        let blocks = hydrateDroid(lines: [
            droidHeader(),
            droidMsg("user", [["type": "text", "text": "<system-reminder>block</system-reminder>"], ["type": "text", "text": "real"]] as [[String: Any]])
        ])
        XCTAssertEqual(blocks?.turns.first?.question, "real")
    }

    func testD4MixedBlocks() throws {
        let assistant: [[String: Any]] = [
            ["type": "text", "text": "ans"],
            ["type": "thinking", "thinking": "secret thoughts"],
            ["type": "toolCall", "name": "read", "arguments": ["path": "/x"]] as [String: Any],
            ["type": "image", "data": "AAAA", "mediaType": "image/png"] as [String: Any],
            ["type": "tool_result", "isError": true, "content": "boom"] as [String: Any]
        ]
        let result = hydrateDroid(lines: [droidHeader(), droidMsg("user", droidText("q")), droidMsg("assistant", assistant)])
        let turn = try XCTUnwrap(result?.turns.first)
        XCTAssertEqual(turn.answer, "ans")
        XCTAssertEqual(turn.thinking, "")
        XCTAssertTrue(turn.log.contains { $0.contains("/x") }, "\(turn.log)")
        XCTAssertTrue(turn.log.contains("Tool execution error"))
        XCTAssertEqual(turn.imageCount, 1)
        XCTAssertFalse("\(turn)".contains("AAAA"))
        XCTAssertFalse("\(turn)".contains("secret thoughts"))
    }

    func testD5OrphanAssistantFirst() throws {
        let result = hydrateDroid(lines: [droidHeader(), droidMsg("assistant", droidText("preamble"))])
        XCTAssertEqual(result?.turns.first?.question, "")
        XCTAssertEqual(result?.turns.first?.answer, "preamble")
    }

    func testD6TrailingUnpairedUser() throws {
        let result = hydrateDroid(lines: [
            droidHeader(),
            droidMsg("user", droidText("what is a pelican?")),
            droidMsg("assistant", droidText("a large seabird")),
            droidMsg("user", droidText("and its wingspan?"))
        ])
        XCTAssertEqual(result?.turns.count, 2)
        XCTAssertEqual(result?.turns.last?.status, .completed)
        XCTAssertEqual(result?.turns.last?.answer, "")
    }

    func testD7HeaderRevalidationRejects() throws {
        let subagent = rhLine(["type": "session_start", "id": "x", "cwd": "/tmp/ws", "callingSessionId": "parent-1"])
        XCTAssertNil(hydrateDroid(lines: [subagent, droidMsg("user", droidText("q"))]))
        XCTAssertNil(hydrateDroid(lines: [droidHeader(cwd: "/tmp/other"), droidMsg("user", droidText("q"))]))
        XCTAssertNil(hydrateDroid(lines: [rhLine(["type": "other", "cwd": "/tmp/ws"]), droidMsg("user", droidText("q"))]))
        // Archived sibling settings file.
        let (url, dir) = rhWrite([droidHeader(), droidMsg("user", droidText("q"))])
        defer { try? FileManager.default.removeItem(at: dir) }
        let stem = url.deletingPathExtension().lastPathComponent
        try rhLine(["archivedAt": "2025-01-01T00:00:00Z"]).write(to: dir.appendingPathComponent(stem + ".settings.json"), atomically: true, encoding: .utf8)
        let snapshot = try XCTUnwrap(SessionSnapshot.capture(url: url))
        XCTAssertNil(RestoredHistory.hydrateDroid(snapshot: snapshot, expectedCwd: "/tmp/ws"))
        // Symlink: capture refuses.
        let link = dir.appendingPathComponent("link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        XCTAssertNil(SessionSnapshot.capture(url: link))
    }

    func testD8ToleranceAndOversizedLines() throws {
        var limits = HydrationLimits.default
        limits.maxLineBytes = 64
        let lines = [
            droidHeader(),
            "",
            "{not json",
            rhLine(["type": "session_info"]),
            droidMsg("mystery", "nope"),
            droidMsg("user", "q1"),
            droidMsg("assistant", "a1")
        ]
        let result = hydrateDroid(lines: lines, limits: limits, trailingNewline: false)
        XCTAssertEqual(result?.turns.map(\.question), ["q1"])
        XCTAssertEqual(result?.turns.first?.answer, "a1")
    }

    func testD9BeyondSummaryCap() throws {
        var lines = [droidHeader(), droidMsg("user", droidText("first q"))]
        let filler = String(repeating: "y", count: 1000)
        for i in 0..<9000 {
            lines.append(rhLine(["type": "future_pad", "data": filler, "i": i]))
        }
        lines.append(droidMsg("assistant", droidText("final answer")))
        let result = hydrateDroid(lines: lines)
        XCTAssertTrue(result?.turns.contains { $0.answer == "final answer" } == true)
    }

    func testD10AssistantExtras() throws {
        let assistant = rhLine(["type": "message", "message": [
            "role": "assistant",
            "content": [["type": "text", "text": "partial"]] as [[String: Any]],
            "usage": ["inputTokens": 10, "outputTokens": 5] as [String: Any],
            "model": "m1", "stopReason": "error", "errorMessage": "boom"
        ] as [String: Any]])
        let result = hydrateDroid(lines: [droidHeader(), droidMsg("user", droidText("q")), assistant])
        let turn = try XCTUnwrap(result?.turns.first)
        XCTAssertEqual(turn.status, .failed)
        XCTAssertEqual(turn.errorMessage, "boom")
        XCTAssertEqual(turn.tokenSummary, "10 in · 5 out")
        XCTAssertEqual(turn.model, "m1")
    }
}
