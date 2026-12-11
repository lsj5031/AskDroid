import Foundation

/// Restored (hydrated) history for session resume: previous messages parsed
/// from the engine session file so the HUD transcript can show them again.
/// Parser layer only — no dependency on AskSession types.

struct RestoredTurn: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case turn, sessionBreak }
    enum Status: Equatable, Sendable { case completed, failed }

    var kind: Kind = .turn
    var question: String
    var answer: String
    var thinking: String = ""
    var log: [String] = []
    var status: Status = .completed
    var errorMessage: String?
    var tokenSummary: String?
    var imageCount: Int = 0
    var entryTimestamp: Date?
    var model: String?
    var helpText: String?
}

struct RestoredParseStats: Equatable, Sendable {
    var malformedLines = 0
    var blankLines = 0
    var oversizedLines = 0
    var unknownRoles = 0
    var unknownEntries = 0
    var truncatedFields = 0
    var fileTruncatedEarly = false
}

struct RestoredHistoryResult: Sendable {
    var turns: [RestoredTurn]
    var firstEntryTimestamp: Date?
    var lastModel: String?
    var stats: RestoredParseStats
}

struct HydrationLimits: Sendable, Equatable {
    var maxSnapshotBytes: UInt64 = 128 * 1024 * 1024
    var maxLineBytes: Int = 32 * 1024 * 1024
    var chunkBytes: Int = 512 * 1024
    var maxQuestionChars = 64 * 1024
    var maxAnswerChars = 256 * 1024
    var maxThinkingChars = 4_000
    var maxHelpChars = 64 * 1024
    var maxLogContentLines = 39
    var maxBashCommandChars = 200
    static let `default` = HydrationLimits()
}

struct SessionSnapshot: Sendable, Equatable {
    let url: URL
    let byteLength: UInt64
    let modificationDate: Date

    /// nil if missing, non-regular, a symlink, or larger than the limit.
    static func capture(url: URL, limits: HydrationLimits = .default) -> SessionSnapshot? {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true,
              let size = values?.fileSize, size >= 0, UInt64(size) <= limits.maxSnapshotBytes
        else { return nil }
        return SessionSnapshot(url: url, byteLength: UInt64(size), modificationDate: values?.contentModificationDate ?? .distantPast)
    }
}

enum RestoredHistory {
    /// Blocks while reading; callers run this via Task.detached. nil = no
    /// hydration (oversize/unreadable/invalid header/version > 3/cancelled).
    /// A valid header-only file yields a non-nil empty result.
    static func hydratePi(url: URL, byteLength: UInt64? = nil,
                          limits: HydrationLimits = .default,
                          isCancelled: @escaping @Sendable () -> Bool = { false }) -> RestoredHistoryResult? {
        let snapshot: SessionSnapshot
        if let byteLength {
            snapshot = SessionSnapshot(url: url, byteLength: byteLength, modificationDate: .distantPast)
        } else if let captured = SessionSnapshot.capture(url: url, limits: limits) {
            snapshot = captured
        } else { return nil }
        return hydratePi(snapshot: snapshot, limits: limits, isCancelled: isCancelled)
    }

    // MARK: - Streaming line reader

    /// Streams complete lines from exactly the snapshot byte range.
    /// Returns false only when cancelled. Oversized lines are skipped and
    /// counted once at their terminating newline.
    static func forEachLine(url: URL, byteLength: UInt64, limits: HydrationLimits,
                            isCancelled: () -> Bool, onLine: (Data) -> Void) -> (completed: Bool, oversizedLines: Int, fileTruncatedEarly: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (false, 0, true) }
        var oversizedLines = 0
        var fileTruncatedEarly = false
        defer { try? handle.close() }
        var remaining = byteLength
        var pending = Data()
        var discarding = false
        func emit(_ line: Data) {
            if line.count > limits.maxLineBytes { oversizedLines += 1; return }
            var line = line
            if line.last == 13 { line.removeLast() }
            onLine(line)
        }
        while remaining > 0 {
            let want = Int(min(UInt64(limits.chunkBytes), remaining))
            let chunk: Data
            do { chunk = try handle.read(upToCount: want) ?? Data() }
            catch { fileTruncatedEarly = true; break }
            if chunk.isEmpty { fileTruncatedEarly = true; break }
            remaining -= UInt64(chunk.count)
            var start = chunk.startIndex
            while let nl = chunk[start...].firstIndex(of: 10) {
                let segment = chunk[start..<nl]
                if discarding {
                    oversizedLines += 1
                    discarding = false
                } else {
                    var line = pending
                    line.append(segment)
                    emit(line)
                }
                pending.removeAll(keepingCapacity: true)
                start = chunk.index(after: nl)
            }
            if start < chunk.endIndex {
                let tail = chunk[start...]
                if !discarding {
                    if pending.count + tail.count > limits.maxLineBytes {
                        discarding = true
                        pending.removeAll(keepingCapacity: true)
                    } else {
                        pending.append(tail)
                    }
                }
            }
            if isCancelled() { return (false, oversizedLines, fileTruncatedEarly) }
        }
        if discarding {
            oversizedLines += 1
        } else if !pending.isEmpty {
            emit(pending)
        }
        return (true, oversizedLines, fileTruncatedEarly)
    }

    // MARK: - Small helpers

    static func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? Double { return Int(number) }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    static func isoDate(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: s) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: s)
    }

    static func truncated(_ s: String, max: Int) -> String {
        s.count <= max ? s : String(s.prefix(max)) + "…[truncated]"
    }

    /// One-line log text: newlines flattened, trimmed, capped at limit
    /// (mirrors PiEngine truncate, PiEngine.swift:776).
    static func truncatedLogLine(_ text: String, limit: Int) -> String {
        let cleaned = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count > limit else { return cleaned }
        return String(cleaned.prefix(limit)) + "…"
    }

    /// Raw text of a message content value, preserving newlines verbatim.
    /// Image blocks are counted only — base64 is never retained.
    static func rawText(from content: Any?, stripSystemReminders: Bool) -> (text: String, imageCount: Int) {
        if let s = content as? String {
            if stripSystemReminders, s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>") {
                return ("", 0)
            }
            return (s, 0)
        }
        guard let blocks = content as? [[String: Any]] else { return ("", 0) }
        var parts: [String] = []
        var images = 0
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                let t = block["text"] as? String ?? ""
                if stripSystemReminders, t.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>") { continue }
                parts.append(t)
            case "image":
                images += 1
            default:
                break
            }
        }
        return (parts.joined(separator: "\n\n"), images)
    }

    // MARK: - Pi pass 1 (index only)

    struct PiIndexEntry: Equatable, Sendable {
        let id: String
        let parentId: String?
        let type: String
        let role: String?
        let firstKeptEntryId: String?
        let timestamp: Date?
    }

    struct PiPass1Result: Sendable {
        let headerVersion: Int
        let headerTimestamp: Date?
        var byId: [String: PiIndexEntry]
        var leafId: String?
    }

    static func hydratePi(snapshot: SessionSnapshot, limits: HydrationLimits = .default,
                          isCancelled: @escaping @Sendable () -> Bool = { false }) -> RestoredHistoryResult? {
        var stats = RestoredParseStats()
        guard let pass1 = parsePass1(url: snapshot.url, byteLength: snapshot.byteLength, limits: limits, stats: &stats, isCancelled: isCancelled) else { return nil }
        guard !stats.fileTruncatedEarly else { return nil }
        let path = activePath(byId: pass1.byId, leafId: pass1.leafId)
        let retained = retainedIDs(path: path)
        guard !isCancelled() else { return nil }
        guard let fragments = parsePass2(url: snapshot.url, byteLength: snapshot.byteLength, headerVersion: pass1.headerVersion, retainedIDs: retained, limits: limits, stats: &stats, isCancelled: isCancelled) else { return nil }
        guard !stats.fileTruncatedEarly else { return nil }
        let turns = group(fragments: fragments, limits: limits)
        let firstTS = fragments.first(where: { fragmentTimestamp($0) != nil }).flatMap { fragmentTimestamp($0) } ?? pass1.headerTimestamp
        var lastModel: String?
        for fragment in fragments {
            if case .assistant(_, _, _, _, _, _, let model, _, _) = fragment, let model { lastModel = model }
        }
        return RestoredHistoryResult(turns: turns, firstEntryTimestamp: firstTS, lastModel: lastModel, stats: stats)
    }

    private static func fragmentTimestamp(_ fragment: RestoredFragment) -> Date? {
        switch fragment {
        case .user(_, _, let ts), .bash(_, _, _, let ts), .customDisplay(_, _, let ts),
             .compaction(_, _, _, let ts), .branchSummary(_, let ts):
            return ts
        case .assistant(_, _, _, _, _, _, _, _, let ts):
            return ts
        case .toolResult, .other:
            return nil
        }
    }

    struct PiWalkOutcome {
        var headerVersion: Int?
        var headerTimestamp: Date?
        var completed: Bool
        var rejected: Bool
        var stats: RestoredParseStats
    }

    /// Shared Pi entry walker for both passes: blank/malformed skipping,
    /// header validation, and v1 synth-id replay happen exactly once here
    /// so pass 1 (index) and pass 2 (projection) can never drift apart.
    /// Blank/malformed/unknown counts land in the outcome stats; pass 1
    /// merges them, pass 2 discards them (already counted in pass 1).
    static func walkPiEntries(url: URL, byteLength: UInt64, limits: HydrationLimits,
                              isCancelled: () -> Bool,
                              onEntry: (_ object: [String: Any], _ id: String, _ headerVersion: Int, _ firstKeptV1: String?) -> Void) -> PiWalkOutcome {
        var walkStats = RestoredParseStats()
        var headerVersion: Int?
        var headerTimestamp: Date?
        var rejected = false
        var sawHeader = false
        var synthCounter = 0
        var positions: [String?] = [nil]
        let (completed, oversized, truncated) = forEachLine(url: url, byteLength: byteLength, limits: limits, isCancelled: isCancelled) { line in
            if rejected { return }
            if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { walkStats.blankLines += 1; return }
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
                walkStats.malformedLines += 1; return
            }
            if !sawHeader {
                sawHeader = true
                guard object["type"] as? String == "session", let id = object["id"] as? String, !id.isEmpty else { rejected = true; return }
                let version = intValue(object["version"]) ?? 1
                guard version <= 3 else { rejected = true; return }
                headerVersion = version
                headerTimestamp = isoDate(object["timestamp"])
                return
            }
            guard let version = headerVersion else { rejected = true; return }
            if object["type"] as? String == "session" { walkStats.unknownEntries += 1; return }
            let id: String
            var firstKeptV1: String?
            if version < 2 {
                synthCounter += 1
                id = "v1-\(synthCounter)"
                if (object["type"] as? String ?? "") == "compaction",
                   let idx = intValue(object["firstKeptEntryIndex"]), idx > 0, idx < positions.count {
                    firstKeptV1 = positions[idx]
                }
                positions.append(id)
            } else {
                guard let rawId = object["id"] as? String, !rawId.isEmpty else { walkStats.unknownEntries += 1; return }
                id = rawId
            }
            onEntry(object, id, version, firstKeptV1)
        }
        walkStats.oversizedLines += oversized
        walkStats.fileTruncatedEarly = walkStats.fileTruncatedEarly || truncated
        return PiWalkOutcome(headerVersion: headerVersion, headerTimestamp: headerTimestamp, completed: completed, rejected: rejected, stats: walkStats)
    }

    static func parsePass1(url: URL, byteLength: UInt64, limits: HydrationLimits,
                           stats: inout RestoredParseStats,
                           isCancelled: () -> Bool) -> PiPass1Result? {
        var byId: [String: PiIndexEntry] = [:]
        var leafId: String?
        var prevId: String?
        let walk = walkPiEntries(url: url, byteLength: byteLength, limits: limits, isCancelled: isCancelled) { object, id, version, firstKeptV1 in
            let entryType = object["type"] as? String ?? ""
            let parentId: String?
            let firstKeptEntryId: String?
            if version < 2 {
                parentId = prevId
                firstKeptEntryId = firstKeptV1
            } else {
                parentId = object["parentId"] as? String
                firstKeptEntryId = object["firstKeptEntryId"] as? String
            }
            prevId = id
            var role: String?
            if entryType == "message", let message = object["message"] as? [String: Any] {
                role = message["role"] as? String
                if version < 3, role == "hookMessage" { role = "custom" }
            }
            byId[id] = PiIndexEntry(id: id, parentId: parentId, type: entryType, role: role, firstKeptEntryId: firstKeptEntryId, timestamp: isoDate(object["timestamp"]))
            leafId = id
        }
        stats.blankLines += walk.stats.blankLines
        stats.malformedLines += walk.stats.malformedLines
        stats.oversizedLines += walk.stats.oversizedLines
        stats.unknownEntries += walk.stats.unknownEntries
        stats.fileTruncatedEarly = stats.fileTruncatedEarly || walk.stats.fileTruncatedEarly
        guard walk.completed, !walk.rejected, let version = walk.headerVersion else { return nil }
        return PiPass1Result(headerVersion: version, headerTimestamp: walk.headerTimestamp, byId: byId, leafId: leafId)
    }

    /// Leaf-to-root walk over parent links. Cycle-guarded (Pi loops forever
    /// on a cycle; we stop instead). Broken chain stops at the gap.
    static func activePath(byId: [String: PiIndexEntry], leafId: String?) -> [PiIndexEntry] {
        guard let leafId, var current = byId[leafId] else { return [] }
        var path: [PiIndexEntry] = []
        var visited = Set<String>()
        while true {
            if visited.contains(current.id) { break }
            visited.insert(current.id)
            path.append(current)
            guard let parentId = current.parentId, let parent = byId[parentId] else { break }
            current = parent
        }
        return path.reversed()
    }

    /// Pi retained window: latest compaction, then its kept range, then
    /// everything after it. Pre-compaction system messages are excluded.
    static func retainedIDs(path: [PiIndexEntry]) -> [String] {
        guard let ci = path.lastIndex(where: { $0.type == "compaction" }) else { return path.map(\.id) }
        var out = [path[ci].id]
        var found = false
        for entry in path[..<ci] {
            if entry.id == path[ci].firstKeptEntryId { found = true }
            if found, !(entry.type == "message" && entry.role == "system") { out.append(entry.id) }
        }
        out.append(contentsOf: path[(ci + 1)...].map(\.id))
        return out
    }

    // MARK: - Fragments (pass-2 projection)

    enum RestoredFragment {
        case user(text: String, imageCount: Int, ts: Date?)
        case assistant(text: String, thinking: String, toolLines: [String], tokenSummary: String?, stopReason: String?, errorMessage: String?, model: String?, imageCount: Int, ts: Date?)
        case toolResult(isError: Bool, imageCount: Int)
        case bash(command: String, exitCode: Int?, cancelled: Bool, ts: Date?)
        case customDisplay(text: String, imageCount: Int, ts: Date?)
        case compaction(isFirstRetained: Bool, tokensBefore: Int?, summary: String, ts: Date?)
        case branchSummary(summary: String, ts: Date?)
        case other
    }

    private static func parsePass2(url: URL, byteLength: UInt64, headerVersion: Int, retainedIDs: [String],
                                   limits: HydrationLimits, stats: inout RestoredParseStats,
                                   isCancelled: () -> Bool) -> [RestoredFragment]? {
        let retainedSet = Set(retainedIDs)
        var fragmentsById: [String: RestoredFragment] = [:]
        var statsBox = stats
        let walk = walkPiEntries(url: url, byteLength: byteLength, limits: limits, isCancelled: isCancelled) { object, id, version, _ in
            guard retainedSet.contains(id) else { return }
            fragmentsById[id] = project(object, headerVersion: version, entryTimestamp: isoDate(object["timestamp"]), retainedFirstId: retainedIDs.first, entryId: id, limits: limits, stats: &statsBox)
        }
        // Blank/malformed/unknown counts were already merged by pass 1;
        // only reader-level stats merge here to avoid double counting.
        statsBox.oversizedLines += walk.stats.oversizedLines
        statsBox.fileTruncatedEarly = statsBox.fileTruncatedEarly || walk.stats.fileTruncatedEarly
        stats = statsBox
        guard walk.completed, !walk.rejected else { return nil }
        return retainedIDs.compactMap { fragmentsById[$0] }
    }

    private static func project(_ object: [String: Any], headerVersion: Int, entryTimestamp: Date?, retainedFirstId: String?, entryId: String, limits: HydrationLimits, stats: inout RestoredParseStats) -> RestoredFragment {
        let entryType = object["type"] as? String ?? ""
        func trunc(_ s: String, _ max: Int) -> (String, Bool) {
            let t = truncated(s, max: max)
            return (t, t != s)
        }
        func counted(_ pair: (String, Bool)) -> String {
            if pair.1 { stats.truncatedFields += 1 }
            return pair.0
        }
        switch entryType {
        case "message":
            guard let msg = object["message"] as? [String: Any] else { stats.unknownRoles += 1; return .other }
            if let v = msg["visibility"] as? String, v != "both" { return .other }
            var role = msg["role"] as? String ?? ""
            if headerVersion < 3, role == "hookMessage" { role = "custom" }
            let ts = entryTimestamp ?? millisecondDate(msg["timestamp"])
            switch role {
            case "user":
                let raw = rawText(from: msg["content"], stripSystemReminders: true)
                return .user(text: counted(trunc(raw.text, limits.maxQuestionChars)), imageCount: raw.imageCount, ts: ts)
            case "assistant":
                return projectAssistant(msg, ts: ts, limits: limits, stats: &stats, trunc: trunc)
            case "toolResult":
                let raw = rawText(from: msg["content"], stripSystemReminders: false)
                return .toolResult(isError: msg["isError"] as? Bool ?? false, imageCount: raw.imageCount)
            case "bashExecution":
                return .bash(command: msg["command"] as? String ?? "", exitCode: intValue(msg["exitCode"]), cancelled: msg["cancelled"] as? Bool ?? false, ts: ts)
            case "custom":
                guard msg["display"] as? Bool == true else { return .other }
                let raw = rawText(from: msg["content"], stripSystemReminders: false)
                return .customDisplay(text: counted(trunc(raw.text, limits.maxAnswerChars)), imageCount: raw.imageCount, ts: ts)
            case "system":
                return .other
            default:
                stats.unknownRoles += 1
                return .other
            }
        case "custom_message":
            guard object["display"] as? Bool == true else { return .other }
            let raw = rawText(from: object["content"], stripSystemReminders: false)
            return .customDisplay(text: counted(trunc(raw.text, limits.maxAnswerChars)), imageCount: raw.imageCount, ts: entryTimestamp)
        case "compaction":
            return .compaction(isFirstRetained: entryId == retainedFirstId, tokensBefore: intValue(object["tokensBefore"]), summary: counted(trunc(object["summary"] as? String ?? "", limits.maxHelpChars)), ts: entryTimestamp)
        case "branch_summary":
            return .branchSummary(summary: counted(trunc(object["summary"] as? String ?? "", limits.maxHelpChars)), ts: entryTimestamp)
        case "context_edit", "custom", "usage", "model_change", "thinking_level_change", "label", "session_info":
            return .other
        default:
            stats.unknownEntries += 1
            return .other
        }
    }

    private static func projectAssistant(_ msg: [String: Any], ts: Date?, limits: HydrationLimits, stats: inout RestoredParseStats, trunc: (String, Int) -> (String, Bool)) -> RestoredFragment {
        let projected = projectContent(msg["content"], stripSystemReminders: false)
        let (answerText, answerTrunc) = trunc(projected.text, limits.maxAnswerChars)
        if answerTrunc { stats.truncatedFields += 1 }
        let (thinkingText, thinkingTrunc) = trunc(projected.thinking, limits.maxThinkingChars)
        if thinkingTrunc { stats.truncatedFields += 1 }
        let modelName: String?
        if let provider = msg["provider"] as? String, let model = msg["model"] as? String, !provider.isEmpty, !model.isEmpty {
            modelName = "\(provider)/\(model)"
        } else {
            modelName = msg["model"] as? String
        }
        let errorMessage = (msg["errorMessage"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        return .assistant(
            text: answerText,
            thinking: thinkingText,
            toolLines: projected.toolLines,
            tokenSummary: PiEngine.tokenUsage(from: msg["usage"])?.summary,
            stopReason: msg["stopReason"] as? String,
            errorMessage: errorMessage,
            model: modelName,
            imageCount: projected.imageCount,
            ts: ts
        )
    }

    static func millisecondDate(_ value: Any?) -> Date? {
        guard let ms = intValue(value) else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    // MARK: - Grouper (fragments -> turns)

    static func group(fragments: [RestoredFragment], limits: HydrationLimits) -> [RestoredTurn] {
        struct Accumulator {
            var question = ""
            var answer = ""
            var thinkingBuf = ""
            var truncated = false
            var log: [String] = []
            var logOverflow = 0
            var hasToolLine = false
            var imageCount = 0
            var tokenSummary: String?
            var model: String?
            var entryTimestamp: Date?
            var hasUser = false
            var hasCustomAnswer = false
            var sawErrorStop = false
            var failureError: String?
        }
        var turns: [RestoredTurn] = []
        var cur: Accumulator?
        var pendingOrphanLog: [String] = []

        func appendLog(_ line: String, to acc: inout Accumulator) {
            let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            if acc.log.last == cleaned { return }
            if acc.log.count < limits.maxLogContentLines { acc.log.append(cleaned) } else { acc.logOverflow += 1 }
        }
        func cappedAppend(_ target: String, _ text: String, cap: Int) -> (String, Bool) {
            guard !text.isEmpty else { return (target, false) }
            let piece = target.isEmpty ? text : target + "\n\n" + text
            if piece.count <= cap { return (piece, false) }
            return (truncated(piece, max: cap), true)
        }
        func ensureTurn(ts: Date?) -> Accumulator {
            if var existing = cur {
                if existing.entryTimestamp == nil { existing.entryTimestamp = ts }
                cur = existing
                return existing
            }
            var acc = Accumulator()
            acc.entryTimestamp = ts
            for line in pendingOrphanLog { appendLog(line, to: &acc) }
            pendingOrphanLog = []
            cur = acc
            return acc
        }
        func flush() {
            guard let acc = cur else { return }
            cur = nil
            var answer = acc.answer
            if acc.truncated, !answer.isEmpty, !answer.hasSuffix("…[truncated]") { answer += "…[truncated]" }
            let prePlaceholderEmpty = answer.isEmpty
            if answer.isEmpty, !acc.hasCustomAnswer, acc.hasToolLine { answer = "(tool calls only)" }
            var log = acc.log
            if acc.imageCount > 0 { log.append("[\(acc.imageCount) image(s) omitted on restore]") }
            if acc.logOverflow > 0 { log.append("+\(acc.logOverflow) more tool calls") }
            turns.append(RestoredTurn(
                question: acc.question,
                answer: answer,
                thinking: prePlaceholderEmpty ? acc.thinkingBuf : "",
                log: log,
                status: acc.sawErrorStop ? .failed : .completed,
                errorMessage: acc.sawErrorStop ? acc.failureError : nil,
                tokenSummary: acc.tokenSummary,
                imageCount: acc.imageCount,
                entryTimestamp: acc.entryTimestamp,
                model: acc.model
            ))
        }

        for fragment in fragments {
            switch fragment {
            case .compaction(let isFirst, let tokens, let summary, let ts):
                if isFirst {
                    flush()
                    let text = tokens.map { "Context compacted — \($0) tokens summarized" } ?? "Context compacted"
                    turns.append(RestoredTurn(kind: .sessionBreak, question: text, answer: "", entryTimestamp: ts, helpText: summary.isEmpty ? nil : summary))
                }
            case .branchSummary(let summary, let ts):
                flush()
                turns.append(RestoredTurn(kind: .sessionBreak, question: "Branch summary", answer: "", entryTimestamp: ts, helpText: summary.isEmpty ? nil : summary))
            case .user(let text, let imgs, let ts):
                flush()
                _ = ensureTurn(ts: ts)
                if var acc = cur {
                    acc.hasUser = true
                    acc.question = truncated(text, max: limits.maxQuestionChars)
                    acc.imageCount += imgs
                    acc.entryTimestamp = acc.entryTimestamp ?? ts
                    cur = acc
                }
            case .assistant(let text, let thinking, let toolLines, let tokens, let stopReason, let errorMessage, let model, let imgs, let ts):
                _ = ensureTurn(ts: ts)
                if var acc = cur {
                    let (newAnswer, answerTrunc) = cappedAppend(acc.answer, text, cap: limits.maxAnswerChars)
                    acc.answer = newAnswer; acc.truncated = acc.truncated || answerTrunc
                    let (newThinking, thinkingTrunc) = cappedAppend(acc.thinkingBuf, thinking, cap: limits.maxThinkingChars)
                    acc.thinkingBuf = newThinking; acc.truncated = acc.truncated || thinkingTrunc
                    for line in toolLines { appendLog(line, to: &acc); acc.hasToolLine = true }
                    if let tokens { acc.tokenSummary = tokens }
                    if let model { acc.model = model }
                    acc.imageCount += imgs
                    if let stopReason, stopReason == "error" || stopReason == "aborted" {
                        acc.sawErrorStop = true
                        acc.failureError = errorMessage ?? (stopReason == "aborted" ? "Pi aborted this turn" : "Pi reported an error")
                    }
                    cur = acc
                }
            case .toolResult(let isError, let imgs):
                if isError {
                    if var acc = cur { appendLog("Tool execution error", to: &acc); cur = acc }
                    else { pendingOrphanLog.append("Tool execution error") }
                }
                if var acc = cur { acc.imageCount += imgs; cur = acc }
            case .bash(let command, let exitCode, let cancelled, let ts):
                let cmdLine = truncatedLogLine("Bash: \(command)", limit: limits.maxBashCommandChars)
                let isError = cancelled || (exitCode != nil && exitCode != 0)
                let exitLine = cancelled ? "Bash cancelled" : exitCode.flatMap { $0 != 0 ? "Bash exited with code \($0)" : nil }
                if cur != nil {
                    if var acc = cur {
                        appendLog(cmdLine, to: &acc); acc.hasToolLine = true
                        if let exitLine { appendLog(exitLine, to: &acc) }
                        cur = acc
                    }
                } else if isError {
                    _ = ensureTurn(ts: ts)
                    if var acc = cur {
                        appendLog(cmdLine, to: &acc); acc.hasToolLine = true
                        if let exitLine { appendLog(exitLine, to: &acc) }
                        cur = acc
                    }
                }
            case .customDisplay(let text, let imgs, let ts):
                if cur != nil {
                    if var acc = cur {
                        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleaned.isEmpty { appendLog(truncatedLogLine(text, limit: 200), to: &acc) }
                        acc.imageCount += imgs
                        cur = acc
                    }
                } else {
                    _ = ensureTurn(ts: ts)
                    if var acc = cur {
                        acc.answer = truncated(text, max: limits.maxAnswerChars)
                        acc.hasCustomAnswer = true
                        acc.imageCount += imgs
                        cur = acc
                    }
                }
            case .other:
                break
            }
        }
        flush()
        return turns
    }

    // MARK: - Droid hydration (Phase 4, linear)

    static func hydrateDroid(snapshot: SessionSnapshot, expectedCwd: String,
                             limits: HydrationLimits = .default,
                             isCancelled: @escaping @Sendable () -> Bool = { false }) -> RestoredHistoryResult? {
        var stats = RestoredParseStats()
        var fragments: [RestoredFragment] = []
        var sawHeader = false
        var rejected = false
        var sawVisibleMessage = false
        let (completed, oversized3, truncated3) = forEachLine(url: snapshot.url, byteLength: snapshot.byteLength, limits: limits, isCancelled: isCancelled) { line in
            if rejected { return }
            if line.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) { stats.blankLines += 1; return }
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { stats.malformedLines += 1; return }
            if !sawHeader {
                sawHeader = true
                guard line.count <= 1024 * 1024, object["type"] as? String == "session_start",
                      let cwd = object["cwd"] as? String, !cwd.isEmpty,
                      SessionHistory.normalizedPath(cwd) == SessionHistory.normalizedPath(expectedCwd),
                      (object["callingSessionId"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) == nil,
                      !SessionHistory.isArchived(snapshot.url)
                else { rejected = true; return }
                return
            }
            guard object["type"] as? String == "message" else { stats.unknownEntries += 1; return }
            guard let message = object["message"] as? [String: Any] else { stats.unknownRoles += 1; return }
            if let v = message["visibility"] as? String, v != "both" { return }
            sawVisibleMessage = true
            let role = message["role"] as? String ?? ""
            let projected = projectContent(message["content"])
            switch role {
            case "user":
                fragments.append(.user(text: truncated(projected.text, max: limits.maxQuestionChars), imageCount: projected.imageCount, ts: nil))
            case "assistant":
                let usage = message["usage"] ?? message["tokenUsage"]
                let tokenSummary = tokenSummary(from: usage)
                let stopReason = message["stopReason"] as? String
                var errorMessage = (message["errorMessage"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
                if errorMessage == nil, stopReason == "error" || stopReason == "aborted" { errorMessage = "Droid reported an error." }
                let modelName: String?
                if let provider = message["provider"] as? String, let model = message["model"] as? String, !provider.isEmpty, !model.isEmpty {
                    modelName = "\(provider)/\(model)"
                } else { modelName = message["model"] as? String }
                fragments.append(.assistant(text: truncated(projected.text, max: limits.maxAnswerChars), thinking: truncated(projected.thinking, max: limits.maxThinkingChars), toolLines: projected.toolLines, tokenSummary: tokenSummary, stopReason: stopReason, errorMessage: errorMessage, model: modelName, imageCount: projected.imageCount, ts: droidTimestamp(message["timestamp"])))
            case "toolResult", "tool_result", "tool":
                fragments.append(.toolResult(isError: message["isError"] as? Bool ?? false, imageCount: projected.imageCount))
            case "custom", "hookMessage":
                if message["display"] as? Bool == true {
                    fragments.append(.customDisplay(text: truncated(projected.text, max: limits.maxAnswerChars), imageCount: projected.imageCount, ts: nil))
                }
            case "system":
                break
            default:
                stats.unknownRoles += 1
            }
        }
        stats.oversizedLines += oversized3
        stats.fileTruncatedEarly = stats.fileTruncatedEarly || truncated3
        guard completed, sawHeader, !rejected, sawVisibleMessage else { return nil }
        if stats.fileTruncatedEarly { return nil }
        let turns = group(fragments: fragments, limits: limits)
        var lastModel: String?
        for fragment in fragments {
            if case .assistant(_, _, _, _, _, _, let model, _, _) = fragment, let model { lastModel = model }
        }
        return RestoredHistoryResult(turns: turns, firstEntryTimestamp: nil, lastModel: lastModel, stats: stats)
    }

    private static func tokenSummary(from usage: Any?) -> String? {
        guard let dict = usage as? [String: Any] else { return nil }
        let tok = TokenUsage(inputTokens: intValue(dict["inputTokens"] ?? dict["input"]), outputTokens: intValue(dict["outputTokens"] ?? dict["output"]))
        return tok.summary
    }

    private static func droidTimestamp(_ value: Any?) -> Date? {
        if let d = isoDate(value) { return d }
        guard let n = intValue(value) else { return nil }
        let seconds = n > 100_000_000_000 ? Double(n) / 1000 : Double(n)
        return Date(timeIntervalSince1970: seconds)
    }

    /// Mixed content projection for Droid shapes: verbatim text, thinking,
    /// tool-call lines, image counts. Bodies/base64 never retained.
    static func projectContent(_ content: Any?, stripSystemReminders: Bool = true) -> (text: String, thinking: String, toolLines: [String], imageCount: Int) {
        if let s = content as? String {
            if stripSystemReminders, s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>") { return ("", "", [], 0) }
            return (s, "", [], 0)
        }
        guard let blocks = content as? [[String: Any]] else { return ("", "", [], 0) }
        var texts: [String] = []
        var thinkingParts: [String] = []
        var toolLines: [String] = []
        var images = 0
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                let t = block["text"] as? String ?? ""
                if stripSystemReminders, t.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<system-reminder>") { continue }
                texts.append(t)
            case "thinking":
                thinkingParts.append(block["thinking"] as? String ?? block["text"] as? String ?? "")
            case "toolCall", "tool_call", "tool_use":
                let toolUse = block["toolUse"] as? [String: Any]
                let name = block["name"] as? String ?? block["toolName"] as? String ?? toolUse?["name"] as? String ?? "tool"
                let args = (block["arguments"] as? [String: Any]) ?? (block["args"] as? [String: Any]) ?? (block["input"] as? [String: Any]) ?? (toolUse?["input"] as? [String: Any]) ?? [:]
                let label = EngineSupport.activityLabel(for: name)
                toolLines.append(PiEngine.toolDetail(from: args).map { "\(label) \($0)" } ?? label)
            case "tool_result", "toolResult":
                if block["isError"] as? Bool == true { toolLines.append("Tool execution error") }
            case "image", "base64":
                images += 1
            default:
                if block["data"] != nil, block["mediaType"] != nil { images += 1 }
            }
        }
        return (texts.joined(separator: "\n\n"), thinkingParts.joined(separator: "\n\n"), toolLines, images)
    }
}

extension SessionHistory {
    /// Newest non-symlink regular <reference>.jsonl under root, or nil.
    static func droidFileURL(reference: String, root: URL) -> URL? {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsPackageDescendants]) else { return nil }
        var best: (url: URL, modified: Date)?
        for case let url as URL in enumerator where url.pathExtension == "jsonl" && url.deletingPathExtension().lastPathComponent == reference {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            let modified = values?.contentModificationDate ?? .distantPast
            if let best, modified < best.modified || (modified == best.modified && url.path >= best.url.path) { continue }
            best = (url, modified)
        }
        return best?.url
    }

    /// Dispatcher used by AskSession. A supplied snapshot is authoritative
    /// (never re-stat/re-resolve); otherwise the file is resolved+captured.
    static func hydrate(summary: SessionSummary, snapshot: SessionSnapshot? = nil, root: URL? = nil,
                        limits: HydrationLimits = .default,
                        isCancelled: @escaping @Sendable () -> Bool = { false }) -> RestoredHistoryResult? {
        switch summary.engine {
        case .pi:
            let snap: SessionSnapshot
            if let snapshot { snap = snapshot }
            else if let captured = SessionSnapshot.capture(url: summary.filePath ?? URL(fileURLWithPath: summary.reference), limits: limits) { snap = captured }
            else { return nil }
            return RestoredHistory.hydratePi(snapshot: snap, limits: limits, isCancelled: isCancelled)
        case .droid:
            let snap: SessionSnapshot
            if let snapshot { snap = snapshot }
            else if let url = summary.filePath ?? droidFileURL(reference: summary.reference, root: root ?? SessionHistory.root(for: .droid)),
                    let captured = SessionSnapshot.capture(url: url, limits: limits) { snap = captured }
            else { return nil }
            return RestoredHistory.hydrateDroid(snapshot: snap, expectedCwd: summary.workingDirectory, limits: limits, isCancelled: isCancelled)
        }
    }
}
