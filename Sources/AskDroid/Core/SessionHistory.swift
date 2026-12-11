import Foundation

/// One saved CLI conversation that AskDroid can continue.
struct SessionSummary: Identifiable, Equatable, Sendable {
    let engine: Engine
    /// Pi: absolute path of the session `.jsonl`. Droid: the session id.
    let reference: String
    /// Absolute session-file URL. Pi: same file as reference (a path).
    /// Droid: the <id>.jsonl found during discovery. Nil only for
    /// hand-constructed summaries; hydration then re-enumerates the store.
    let filePath: URL?
    let title: String
    let firstPrompt: String?
    let lastActivity: Date
    let workingDirectory: String
    /// Exact up to the summarize scan cap; beyond it a lower bound over
    /// the scanned prefix.
    let messageCount: Int
    /// The session's folder (and, for Pi, its file) still exists. Pi
    /// silently starts a brand-new session for a missing `--session` path,
    /// so an unavailable row must never be resumed.
    let isAvailable: Bool

    init(engine: Engine, reference: String, filePath: URL? = nil, title: String,
         firstPrompt: String?, lastActivity: Date, workingDirectory: String,
         messageCount: Int, isAvailable: Bool) {
        self.engine = engine
        self.reference = reference
        self.filePath = filePath
        self.title = title
        self.firstPrompt = firstPrompt
        self.lastActivity = lastActivity
        self.workingDirectory = workingDirectory
        self.messageCount = messageCount
        self.isAvailable = isAvailable
    }

    var id: String { "\(engine.rawValue):\(reference)" }
}

/// Reads the engines' own session stores (`~/.pi/agent/sessions`,
/// `~/.factory/sessions`). Blocking file IO — call off the main actor.
enum SessionHistory {
    static let maximumSessions = 100
    static let untitled = "Untitled session"

    static func root(for engine: Engine, home: String = NSHomeDirectory()) -> URL {
        let base = URL(fileURLWithPath: home, isDirectory: true)
        switch engine {
        case .pi: return base.appendingPathComponent(".pi/agent/sessions", isDirectory: true)
        case .droid: return base.appendingPathComponent(".factory/sessions", isDirectory: true)
        }
    }

    /// Newest-first sessions for `engine`. A non-nil `workspace` keeps only
    /// sessions started in that directory.
    static func discover(
        engine: Engine,
        workspace: String?,
        root: URL? = nil,
        limit: Int = maximumSessions
    ) -> [SessionSummary] {
        let root = root ?? Self.root(for: engine)
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }

        var files: [(url: URL, modified: Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            // A symlink planted in the sessions store must not redirect
            // resume (pi --session <path>) outside the store.
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            files.append((url, values?.contentModificationDate ?? .distantPast))
        }
        // Sorting by mtime first means only the newest files get opened;
        // the stores hold hundreds of sessions.
        files.sort { $0.modified != $1.modified ? $0.modified > $1.modified : $0.url.path < $1.url.path }

        let wanted = workspace.map { normalizedPath($0) }
        var seen = Set<String>()
        var results: [SessionSummary] = []
        for file in files {
            guard results.count < limit else { break }
            guard let summary = summarize(file.url, engine: engine, modified: file.modified, workspace: wanted),
                  seen.insert(summary.reference).inserted
            else { continue }
            results.append(summary)
        }
        return results
    }

    /// `workspace` must already be `normalizedPath`-ed; a mismatch returns
    /// nil before the body is scanned.
    static let maxSummaryScanBytes = 8 * 1024 * 1024

    static func summarize(_ url: URL, engine: Engine, modified: Date, workspace: String? = nil,
                          maxScannedBytes: Int = maxSummaryScanBytes) -> SessionSummary? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let newline = UInt8(ascii: "\n")
        let headerEnd = data.firstIndex(of: newline) ?? data.endIndex
        // A >1 MiB first line is not a session file (headers are small JSON).
        guard headerEnd - data.startIndex <= 1024 * 1024 else { return nil }
        guard let header = object(data[data.startIndex..<headerEnd]),
              let cwd = header["cwd"] as? String, !cwd.isEmpty
        else { return nil }
        if let workspace, normalizedPath(cwd) != workspace { return nil }

        let reference: String
        var headerTitle: String?
        switch engine {
        case .pi:
            guard header["type"] as? String == "session", header["id"] is String else { return nil }
            reference = url.path
        case .droid:
            guard header["type"] as? String == "session_start" else { return nil }
            // Subagent runs are children of another session, not
            // conversations the user started.
            if let parent = header["callingSessionId"] as? String, !parent.isEmpty { return nil }
            if isArchived(url) { return nil }
            reference = url.deletingPathExtension().lastPathComponent
            // Droid's placeholder until it names the session.
            headerTitle = clean(header["title"] as? String).flatMap { $0 == "New Session" ? nil : $0 }
        }

        // Bounded scan: only complete lines within the cap (never parse a
        // partial trailing line). Degradation past the cap is cosmetic:
        // partial count, possibly a missed late rename.
        let capEnd = min(data.endIndex, headerEnd + maxScannedBytes)
        var scanEnd = capEnd
        if capEnd < data.endIndex {
            if let lastNewline = data[headerEnd..<capEnd].lastIndex(of: newline) {
                scanEnd = lastNewline
            } else {
                scanEnd = headerEnd
            }
        }
        var messageCount = 0
        var firstPrompt: String?
        var piName: String?
        for line in data[headerEnd..<scanEnd].split(separator: newline, omittingEmptySubsequences: true) {
            switch entryType(line) {
            case "message":
                guard let entry = object(line), let message = entry["message"] as? [String: Any] else { continue }
                if let visibility = message["visibility"] as? String, visibility != "both" { continue }
                messageCount += 1
                if firstPrompt == nil, message["role"] as? String == "user" {
                    firstPrompt = userText(message["content"])
                }
            case "session_info":
                if let name = clean(object(line)?["name"] as? String) {
                    piName = name
                }
            default:
                continue
            }
        }

        // Opened-then-abandoned sessions have nothing to continue.
        guard messageCount > 0 else { return nil }
        let title = (engine == .pi ? piName : headerTitle) ?? firstPrompt ?? untitled
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        // Store the expanded cwd: engines use it verbatim as the process
        // cwd and for existence checks, where a "~/" prefix would fail.
        let expandedCwd = (cwd as NSString).expandingTildeInPath
        let folderExists = manager.fileExists(atPath: expandedCwd, isDirectory: &isDirectory) && isDirectory.boolValue
        return SessionSummary(
            engine: engine,
            reference: reference,
            filePath: url,
            title: title,
            firstPrompt: firstPrompt,
            lastActivity: modified,
            workingDirectory: expandedCwd,
            messageCount: messageCount,
            isAvailable: folderExists && (engine != .pi || manager.fileExists(atPath: url.path))
        )
    }

    /// Both stores write `type` as the first key, so the common case skips
    /// JSON parsing entirely; anything else falls back to a real parse.
    private static func entryType(_ line: Data.SubSequence) -> String? {
        let prefix = Array(#"{"type":""#.utf8)
        if line.starts(with: prefix) {
            let rest = line.dropFirst(prefix.count)
            if let end = rest.firstIndex(of: UInt8(ascii: "\"")) {
                return String(decoding: rest[rest.startIndex..<end], as: UTF8.self)
            }
        }
        return object(line)?["type"] as? String
    }

    private static func object(_ line: Data.SubSequence) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
    }

    /// Droid keeps `archivedAt` in a sibling `<id>.settings.json`.
    static func isArchived(_ url: URL) -> Bool {
        let settingsURL = url.deletingPathExtension().appendingPathExtension("settings.json")
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let archived = settings["archivedAt"]
        else { return false }
        return !(archived is NSNull)
    }

    /// The typed prompt, skipping injected `<system-reminder>` blocks.
    private static func userText(_ content: Any?) -> String? {
        if let text = content as? String {
            return clean(text)
        }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let texts = blocks.compactMap { block -> String? in
            guard block["type"] as? String == "text", let text = block["text"] as? String else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.hasPrefix("<system-reminder>") ? nil : trimmed
        }
        return clean(texts.joined(separator: " "))
    }

    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Symlink-resolved, no trailing slash, case-folded only on
    /// case-insensitive volumes: Pi records `/private/tmp` where settings
    /// may say `/tmp`. Lowercasing unconditionally would conflate
    /// `/Foo` and `/foo` on case-sensitive volumes.
    static func normalizedPath(_ path: String, volumeIsCaseInsensitive: Bool? = nil) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        var resolved = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
        while resolved.count > 1, resolved.hasSuffix("/") {
            resolved.removeLast()
        }
        let insensitive = volumeIsCaseInsensitive ?? isCaseInsensitiveVolume(forPath: resolved)
        return insensitive ? resolved.lowercased() : resolved
    }

    private static func isCaseInsensitiveVolume(forPath path: String) -> Bool {
        var url = URL(fileURLWithPath: path)
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            url = url.deletingLastPathComponent()
        }
        // No public volume query at our deployment target: probe by asking
        // for a case variant of an existing ancestor. A variant that differs
        // from the real path can only exist on a case-insensitive volume.
        let variants = [url.path.uppercased(), url.path.lowercased()].filter { $0 != url.path }
        if variants.contains(where: { FileManager.default.fileExists(atPath: $0) }) { return true }
        return variants.isEmpty
    }
}
